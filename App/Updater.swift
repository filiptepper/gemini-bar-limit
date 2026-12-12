import Foundation
import CryptoKit
import AppKit

struct SemVer: Comparable, Equatable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let maj = Int(parts[0]), maj >= 0,
              let min = Int(parts[1]), min >= 0,
              let pat = Int(parts[2]), pat >= 0 else {
            return nil
        }
        self.major = maj
        self.minor = min
        self.patch = pat
    }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    var string: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

struct UpdateRelease: Equatable {
    let version: SemVer
    let tagName: String
    let zipURL: URL
    let sha256URL: URL
    let htmlURL: URL
}

enum UpdateInstallMode: Equatable {
    case selfReplace
    case homebrew
    case manual
}

enum UpdaterError: Error, Equatable {
    case invalidReleasePayload
    case invalidChecksum
    case checksumMismatch
    case extractionFailed
    case verificationFailed
    case replaceFailed
}

@MainActor
final class AppUpdater: ObservableObject {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/filiptepper/gemini-bar-limit/releases/latest")!
    static let expectedBundleID = "dev.local.geminibarlimit"
    static let checkInterval: TimeInterval = 86_400

    @Published private(set) var availableRelease: UpdateRelease?
    @Published private(set) var checking = false
    @Published private(set) var installing = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var statusMessage: String?
    @Published var autoInstall: Bool {
        didSet { defaults.set(autoInstall, forKey: "autoInstallUpdates") }
    }

    let currentVersion: SemVer
    let bundleURL: URL
    private let defaults: UserDefaults
    private let clock: () -> Date
    private let fetchData: @Sendable (URL) async throws -> Data
    private let isWritable: (String) -> Bool
    private var loop: Task<Void, Never>?

    init(
        currentVersion: SemVer? = nil,
        bundleURL: URL = Bundle.main.bundleURL,
        defaults: UserDefaults = .standard,
        clock: @escaping () -> Date = { Date() },
        fetchData: (@Sendable (URL) async throws -> Data)? = nil,
        isWritable: @escaping (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) }
    ) {
        let bundleVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(SemVer.init)
        let resolvedVersion = currentVersion ?? bundleVer ?? SemVer(major: 0, minor: 0, patch: 0)
        self.currentVersion = resolvedVersion
        self.bundleURL = bundleURL
        self.defaults = defaults
        self.clock = clock
        self.isWritable = isWritable
        self.autoInstall = defaults.bool(forKey: "autoInstallUpdates")
        self.fetchData = fetchData ?? { url in
            try await Self.defaultFetchData(url: url, userAgentVersion: resolvedVersion.string)
        }
    }

    deinit { loop?.cancel() }

    var installMode: UpdateInstallMode {
        Self.installMode(bundleURL: bundleURL, isWritable: isWritable)
    }

    func start(isPaused: @escaping @MainActor () -> Bool) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            // Let initial /usage fetch settle first.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if !isPaused() {
                    await self.checkForUpdates(userInitiated: false)
                }
                try? await Task.sleep(nanoseconds: UInt64(Self.checkInterval * 1_000_000_000))
            }
        }
    }

    func checkForUpdates(userInitiated: Bool) async {
        guard !checking, !installing else { return }
        checking = true
        defer { checking = false }

        do {
            let data = try await fetchData(Self.latestReleaseURL)
            lastChecked = clock()
            if let release = try Self.selectRelease(from: data, currentVersion: currentVersion) {
                availableRelease = release
                statusMessage = nil
                if autoInstall && !userInitiated && installMode == .selfReplace {
                    await installAvailableUpdate()
                }
            } else {
                availableRelease = nil
                statusMessage = userInitiated ? "Up to date (v\(currentVersion.string))" : nil
            }
        } catch {
            if userInitiated {
                statusMessage = "Update check failed"
            }
        }
    }

    func installAvailableUpdate() async {
        guard let release = availableRelease, !installing else { return }
        switch installMode {
        case .manual:
            NSWorkspace.shared.open(release.htmlURL)
            return
        case .homebrew:
            let cmd = "brew upgrade --cask filiptepper/tap/gemini-bar-limit"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(cmd, forType: .string)
            statusMessage = "Copied: \(cmd)"
            return
        case .selfReplace:
            break
        }

        installing = true
        statusMessage = "Downloading v\(release.version.string)…"

        let fm = FileManager.default
        let stageDir = fm.temporaryDirectory.appendingPathComponent("GeminiBarLimit-update-\(UUID().uuidString)", isDirectory: true)
        var cleanupStage = true
        defer {
            installing = false
            if cleanupStage { try? fm.removeItem(at: stageDir) }
        }

        do {
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let shaData = try await fetchData(release.sha256URL)
            guard let shaText = String(data: shaData, encoding: .utf8),
                  let expectedHex = Self.parseSHA256(shaText) else {
                throw UpdaterError.invalidChecksum
            }

            let zipData = try await fetchData(release.zipURL)
            guard Self.verifySHA256(data: zipData, expectedHex: expectedHex) else {
                throw UpdaterError.checksumMismatch
            }

            let zipFile = stageDir.appendingPathComponent("update.zip")
            try zipData.write(to: zipFile)

            let extractDir = stageDir.appendingPathComponent("extracted", isDirectory: true)
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            guard Self.runSync("/usr/bin/ditto", ["-x", "-k", zipFile.path, extractDir.path]) == 0 else {
                throw UpdaterError.extractionFailed
            }

            let extractedApp = extractDir.appendingPathComponent("GeminiBarLimit.app", isDirectory: true)
            guard fm.fileExists(atPath: extractedApp.path),
                  Bundle(url: extractedApp)?.bundleIdentifier == Self.expectedBundleID,
                  Self.runSync("/usr/bin/codesign", ["--verify", "--deep", "--strict", extractedApp.path]) == 0 else {
                throw UpdaterError.verificationFailed
            }

            try Self.launchSwapAndRestart(stagedApp: extractedApp, targetApp: bundleURL)
            cleanupStage = false
            NSApplication.shared.terminate(nil)
        } catch UpdaterError.checksumMismatch {
            statusMessage = "Update checksum mismatch"
        } catch UpdaterError.verificationFailed {
            statusMessage = "Update bundle verification failed"
        } catch {
            statusMessage = "Update failed — open release manually"
        }
    }

    // MARK: - Pure helpers

    private struct RawRelease: Decodable {
        var tagName: String
        var draft: Bool
        var prerelease: Bool
        var htmlURL: String
        var assets: [RawAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft
            case prerelease
            case htmlURL = "html_url"
            case assets
        }
    }

    private struct RawAsset: Decodable {
        var name: String
        var browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    static func selectRelease(from data: Data, currentVersion: SemVer) throws -> UpdateRelease? {
        let raw: RawRelease
        do {
            raw = try JSONDecoder().decode(RawRelease.self, from: data)
        } catch {
            throw UpdaterError.invalidReleasePayload
        }
        guard !raw.draft, !raw.prerelease,
              let ver = SemVer(raw.tagName),
              ver > currentVersion,
              let htmlURL = URL(string: raw.htmlURL) else {
            return nil
        }

        let zipName = "GeminiBarLimit-\(ver.string)-macOS.zip"
        let shaName = "\(zipName).sha256"
        guard let zipAsset = raw.assets.first(where: { $0.name == zipName }),
              let shaAsset = raw.assets.first(where: { $0.name == shaName }),
              let zipURL = URL(string: zipAsset.browserDownloadURL),
              let shaURL = URL(string: shaAsset.browserDownloadURL) else {
            return nil
        }

        return UpdateRelease(
            version: ver,
            tagName: raw.tagName,
            zipURL: zipURL,
            sha256URL: shaURL,
            htmlURL: htmlURL
        )
    }

    static func parseSHA256(_ text: String) -> String? {
        guard let token = text.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
        let hex = token.lowercased()
        guard hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return hex
    }

    static func verifySHA256(data: Data, expectedHex: String) -> Bool {
        let digest = SHA256.hash(data: data)
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        return actual == expectedHex.lowercased()
    }

    static func installMode(
        bundleURL: URL,
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) }
    ) -> UpdateInstallMode {
        let resolved = bundleURL.resolvingSymlinksInPath()
        guard resolved.pathExtension == "app" else { return .manual }
        if bundleURL.path.contains("/Caskroom/") || resolved.path.contains("/Caskroom/") { return .homebrew }
        let parent = bundleURL.deletingLastPathComponent()
        guard isWritable(bundleURL.path) && isWritable(parent.path) else { return .manual }
        return .selfReplace
    }

    // MARK: - Process & HTTP helpers

    @Sendable
    private static func defaultFetchData(url: URL, userAgentVersion: String) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("GeminiBarLimit/\(userAgentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw UpdaterError.invalidReleasePayload
        }
        return data
    }

    private static func runSync(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }

    private static func launchSwapAndRestart(stagedApp: URL, targetApp: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let backup = targetApp.deletingLastPathComponent()
            .appendingPathComponent(".\(targetApp.lastPathComponent).bak-\(pid)")
        let script = """
        pid="$1"; src="$2"; dst="$3"; bak="$4"
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
          sleep 0.1
          i=$((i + 1))
        done
        rm -rf "$bak"
        if mv "$dst" "$bak"; then
          if mv "$src" "$dst"; then
            rm -rf "$bak"
            rm -rf "$(dirname "$(dirname "$src")")"
            open -n "$dst"
          else
            mv "$bak" "$dst" || true
            exit 1
          fi
        else
          exit 1
        fi
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "updater", "\(pid)", stagedApp.path, targetApp.path, backup.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            throw UpdaterError.replaceFailed
        }
    }
}
