import Foundation

// MARK: - Errors

enum UsageError: Error, Equatable {
    case cliNotFound
    case notAuthenticated
    case timedOut
    case offline
    case processFailed(status: Int32)
    case launchFailed(String)
    case unexpectedFormat
    case noSubscriptionData
    case cancelled

    /// Short, friendly, actionable text. Never includes raw CLI output.
    var message: String {
        switch self {
        case .cliNotFound:
            return "Antigravity CLI (agy) not found. Install it from https://antigravity.google/download, then sign in."
        case .notAuthenticated:
            return "Antigravity CLI isn't signed in. Run `agy` in Terminal and sign in once."
        case .timedOut:
            return "Antigravity CLI took too long to respond. Will retry."
        case .offline:
            return "Couldn't reach Antigravity (offline?). Will retry."
        case .processFailed(let status):
            return "Antigravity CLI exited with an error (code \(status)). Will retry."
        case .launchFailed:
            return "Couldn't start Antigravity CLI. Check that the installed binary is executable."
        case .unexpectedFormat:
            return "Antigravity CLI's usage output changed and couldn't be read. Please update GeminiBarLimit or check `agy -p /usage --output-format json`."
        case .noSubscriptionData:
            return "No usage limits reported. Limits are shown only when signed in with an Antigravity plan."
        case .cancelled:
            return ""
        }
    }
}

// MARK: - Process running

struct ProcessResult: Equatable {
    var status: Int32?
    var stdout: String
    var stderr: String
    var timedOut: Bool
    var truncated: Bool
    var launchError: String?
    var cancelled: Bool = false
}

protocol ProcessRunning: Sendable {
    func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) async -> ProcessResult
}

/// Runs a child process with no shell, separate stdout/stderr pipes drained concurrently,
/// task cancellation support, a hard timeout, and per-stream output caps.
struct SystemProcessRunner: ProcessRunning {
    func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) async -> ProcessResult {
        let job = Job(maxBytes: maxOutputBytes)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                job.start(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    timeout: timeout,
                    continuation: cont
                )
            }
        } onCancel: {
            job.cancel()
        }
    }

    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var stdoutBuffer = Data()
        private var stderrBuffer = Data()
        private var stdoutEOF = false
        private var stderrEOF = false
        private var truncated = false
        private var timedOut = false
        private var cancelled = false
        private var cancelRequested = false
        private var startedProcess = false
        private var finished = false
        private var terminated = false
        private var status: Int32?
        private let maxBytes: Int
        private var continuation: CheckedContinuation<ProcessResult, Never>?
        private let process = Process()
        private let stdoutPipe = Pipe()
        private let stderrPipe = Pipe()
        private var timeoutWorkItem: DispatchWorkItem?

        init(maxBytes: Int) {
            self.maxBytes = maxBytes
        }

        func start(
            executable: URL,
            arguments: [String],
            environment: [String: String],
            workingDirectory: URL,
            timeout: TimeInterval,
            continuation: CheckedContinuation<ProcessResult, Never>
        ) {
            lock.lock()
            self.continuation = continuation
            if cancelRequested || Task.isCancelled {
                self.cancelled = true
                lock.unlock()
                finish()
                return
            }
            lock.unlock()

            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = workingDirectory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            attachReader(stdoutPipe.fileHandleForReading, isStdout: true)
            attachReader(stderrPipe.fileHandleForReading, isStdout: false)

            process.terminationHandler = { p in
                self.lock.lock()
                self.status = p.terminationStatus
                self.terminated = true
                self.lock.unlock()
                self.maybeFinish()
            }

            do {
                try process.run()
            } catch {
                finish(launchError: error.localizedDescription)
                return
            }

            lock.lock()
            startedProcess = true
            let cancelledDuringLaunch = cancelRequested || Task.isCancelled
            if cancelledDuringLaunch { cancelled = true }
            lock.unlock()

            if cancelledDuringLaunch {
                terminateProcessAndForceFinish()
                return
            }

            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let done = self.finished
                if !done { self.timedOut = true }
                self.lock.unlock()
                guard !done else { return }
                self.terminateProcessAndForceFinish()
            }
            timeoutWorkItem = workItem
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: workItem)
        }

        func cancel() {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            cancelRequested = true
            cancelled = true
            let shouldTerminate = startedProcess
            let hasContinuation = continuation != nil
            lock.unlock()

            if shouldTerminate {
                terminateProcessAndForceFinish()
            } else if hasContinuation {
                finish()
            }
        }

        private func terminateProcessAndForceFinish() {
            if process.isRunning {
                process.terminate()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                if self.process.isRunning {
                    kill(self.process.processIdentifier, SIGKILL)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.finish()
                }
            }
        }

        private func attachReader(_ handle: FileHandle, isStdout: Bool) {
            handle.readabilityHandler = { h in
                let data = h.availableData
                self.lock.lock()
                if data.isEmpty {
                    if isStdout { self.stdoutEOF = true } else { self.stderrEOF = true }
                } else {
                    var currentCount = isStdout ? self.stdoutBuffer.count : self.stderrBuffer.count
                    if currentCount < self.maxBytes {
                        let room = self.maxBytes - currentCount
                        let slice = data.prefix(room)
                        if isStdout {
                            self.stdoutBuffer.append(slice)
                        } else {
                            self.stderrBuffer.append(slice)
                        }
                        currentCount += slice.count
                        if data.count > room { self.truncated = true }
                    } else {
                        self.truncated = true
                    }
                }
                let isEOF = isStdout ? self.stdoutEOF : self.stderrEOF
                self.lock.unlock()
                if isEOF {
                    h.readabilityHandler = nil
                    self.maybeFinish()
                }
            }
        }

        private func maybeFinish() {
            lock.lock()
            let ready = terminated && stdoutEOF && stderrEOF
            lock.unlock()
            if ready { finish() }
        }

        private func finish(launchError: String? = nil) {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            finished = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            let cont = continuation
            continuation = nil
            let result = ProcessResult(
                status: status,
                stdout: String(decoding: stdoutBuffer, as: UTF8.self),
                stderr: String(decoding: stderrBuffer, as: UTF8.self),
                timedOut: timedOut,
                truncated: truncated,
                launchError: launchError,
                cancelled: cancelled
            )
            lock.unlock()
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            cont?.resume(returning: result)
        }
    }
}

// MARK: - Executable discovery

enum AgyLocator {
    static func candidatePaths(home: String, pathEnv: String?) -> [String] {
        var candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(home)/.gemini/bin/agy",
        ]
        // GUI apps launch with a minimal PATH, but include any entries present.
        candidates += (pathEnv ?? "").split(separator: ":").map { "\($0)/agy" }
        return candidates
    }

    /// Auto-discovery first; `customPath` is tried if none of the standard locations exist.
    static func find(
        home: String = NSHomeDirectory(),
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        customPath: String? = nil,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        var seen = Set<String>()
        var all = candidatePaths(home: home, pathEnv: pathEnv)
        if let customPath, !customPath.isEmpty {
            all.append((customPath as NSString).expandingTildeInPath)
        }
        for path in all where seen.insert(path).inserted {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if isExecutable(resolved) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}

// MARK: - Service

protocol UsageFetching: Sendable {
    func fetch() async -> Result<UsageReport, UsageError>
}

struct GeminiUsageService: UsageFetching {
    var runner: ProcessRunning = SystemProcessRunner()
    var locate: @Sendable () -> URL? = {
        AgyLocator.find(customPath: UserDefaults.standard.string(forKey: "customCLIPath"))
    }
    var checkReachability: @Sendable () async -> Bool = { await GeminiUsageService.defaultReachabilityCheck() }
    var timeout: TimeInterval = 20
    var maxOutputBytes = 256 * 1024
    var now: @Sendable () -> Date = { Date() }

    @Sendable static func defaultReachabilityCheck() async -> Bool {
        guard !Task.isCancelled else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 4
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com")!)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 3

        do {
            let (_, response) = try await session.data(for: request)
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }

    func fetch() async -> Result<UsageReport, UsageError> {
        if Task.isCancelled { return .failure(.cancelled) }
        guard let exe = locate() else { return .failure(.cliNotFound) }
        guard await checkReachability() else {
            return Task.isCancelled ? .failure(.cancelled) : .failure(.offline)
        }
        if Task.isCancelled { return .failure(.cancelled) }

        let home = NSHomeDirectory()
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "\(home)/.gemini/bin",
        ].joined(separator: ":")
        env["NO_COLOR"] = "1"
        // Prevent agy from launching an interactive browser OAuth flow during background polling.
        env["CI"] = "true"

        let result = await runner.run(
            executable: exe,
            arguments: ["-p", "/usage", "--output-format", "json", "--print-timeout", "15s"],
            environment: env,
            workingDirectory: URL(fileURLWithPath: home),
            timeout: timeout,
            maxOutputBytes: maxOutputBytes
        )
        return Self.interpret(result, now: now())
    }

    static func interpret(_ r: ProcessResult, now: Date) -> Result<UsageReport, UsageError> {
        if r.cancelled { return .failure(.cancelled) }
        if let e = r.launchError { return .failure(.launchFailed(e)) }
        if r.timedOut { return .failure(.timedOut) }

        switch Result(catching: { try UsageParser.parse(r.stdout, now: now) }) {
        case .success(let report):
            return .success(report)
        case .failure(let err):
            var parts = [r.stderr, r.stdout]
            if case .cliError(let msg) = err as? UsageParseError {
                parts.append(msg)
            }
            let lower = parts.joined(separator: "\n").lowercased()

            if ["authentication", "not logged in", "login", "unauthorized", "unauthenticated", "sign in"]
                .contains(where: lower.contains) {
                return .failure(.notAuthenticated)
            }
            if ["enotfound", "econnrefused", "econnreset", "etimedout", "no such host",
                "network", "offline", "dial tcp", "could not connect", "unable to connect"]
                .contains(where: lower.contains) {
                return .failure(.offline)
            }
            if let s = r.status, s != 0 {
                return .failure(.processFailed(status: s))
            }
            if (err as? UsageParseError) == .noUsageData {
                return .failure(lower.contains("api key") || lower.contains("byok") ? .noSubscriptionData : .unexpectedFormat)
            }
            return .failure(.unexpectedFormat)
        }
    }
}
