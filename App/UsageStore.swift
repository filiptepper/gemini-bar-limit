import Foundation
import Combine

enum PauseReason: Hashable {
    case systemSleep
    case screenSleep
    case screenLocked
    case offline
}

enum MenuBarMode: String, CaseIterable {
    case gemini5h = "gemini5h"
    case geminiWeekly = "geminiWeekly"
    case geminiHighest = "geminiHighest"

    var title: String {
        switch self {
        case .gemini5h: return "Gemini 5-hour"
        case .geminiWeekly: return "Gemini Weekly"
        case .geminiHighest: return "Highest Gemini limit"
        }
    }
}

/// How close the primary Gemini bucket is to its limit, based on percent used
/// (independent of the used/remaining display toggle).
enum AlertLevel: Int, Comparable {
    case normal = 0, warning, critical

    static let warningThreshold = 80
    static let criticalThreshold = 95

    init(percentUsed: Int) {
        if percentUsed >= Self.criticalThreshold { self = .critical }
        else if percentUsed >= Self.warningThreshold { self = .warning }
        else { self = .normal }
    }

    static func < (a: AlertLevel, b: AlertLevel) -> Bool { a.rawValue < b.rawValue }
}

@MainActor
final class UsageStore: ObservableObject {
    static let allowedIntervals: [TimeInterval] = [60, 300, 600]
    static let maxBackoff: TimeInterval = 600

    @Published private(set) var report: UsageReport?
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var lastError: UsageError?
    @Published private(set) var refreshing = false
    @Published private(set) var consecutiveFailures = 0
    @Published private(set) var pauseReasons: Set<PauseReason> = []

    @Published var showRemaining: Bool {
        didSet { defaults.set(showRemaining, forKey: "showRemaining") }
    }
    @Published var soundAlerts: Bool {
        didSet { defaults.set(soundAlerts, forKey: "soundAlerts") }
    }
    @Published var colorAlerts: Bool {
        didSet { defaults.set(colorAlerts, forKey: "colorAlerts") }
    }
    @Published var refreshInterval: TimeInterval {
        didSet {
            defaults.set(refreshInterval, forKey: "refreshInterval")
            if loop != nil, !isPaused { reschedule() }
        }
    }
    @Published var menuBarMode: MenuBarMode {
        didSet {
            defaults.set(menuBarMode.rawValue, forKey: "menuBarMode")
            if let bucket = primaryBucket {
                announcedLevel = AlertLevel(percentUsed: bucket.percentUsed)
            }
        }
    }

    private let service: UsageFetching
    private let defaults: UserDefaults
    private let clock: () -> Date
    private let playAlert: (AlertLevel) -> Void
    private var loop: Task<Void, Never>?
    private var inFlightRefresh: Task<Void, Never>?
    private var started = false
    private(set) var wakeGraceUntil: Date?
    /// Highest level already announced for the active bucket; drops back after a reset.
    private(set) var announcedLevel: AlertLevel = .normal

    var isPaused: Bool { !pauseReasons.isEmpty }

    init(
        service: UsageFetching,
        defaults: UserDefaults = .standard,
        clock: @escaping () -> Date = { Date() },
        playAlert: @escaping (AlertLevel) -> Void = { _ in }
    ) {
        self.service = service
        self.defaults = defaults
        self.clock = clock
        self.playAlert = playAlert
        self.showRemaining = defaults.bool(forKey: "showRemaining")
        self.soundAlerts = defaults.bool(forKey: "soundAlerts")
        self.colorAlerts = defaults.bool(forKey: "colorAlerts")
        let savedInterval = defaults.double(forKey: "refreshInterval")
        self.refreshInterval = Self.allowedIntervals.contains(savedInterval) ? savedInterval : 60
        let savedMode = defaults.string(forKey: "menuBarMode").flatMap(MenuBarMode.init(rawValue:))
        self.menuBarMode = savedMode ?? .gemini5h
    }

    deinit {
        loop?.cancel()
        inFlightRefresh?.cancel()
    }

    // MARK: Scheduling & Lifecycle

    func start() {
        started = true
        guard !isPaused, loop == nil else { return }
        reschedule()
    }

    func pause(reason: PauseReason) {
        pauseReasons.insert(reason)
        loop?.cancel()
        loop = nil
        inFlightRefresh?.cancel()
        inFlightRefresh = nil
    }

    func resume(reason: PauseReason, settleDelay: TimeInterval = 0) {
        pauseReasons.remove(reason)
        if settleDelay > 0 {
            let target = clock().addingTimeInterval(settleDelay)
            wakeGraceUntil = max(wakeGraceUntil ?? .distantPast, target)
        }
        if pauseReasons.isEmpty, started, loop == nil {
            reschedule()
        }
    }

    /// Delay until the next automatic refresh: the user's interval, doubled per consecutive failure, capped.
    var nextDelay: TimeInterval {
        guard consecutiveFailures > 0 else { return refreshInterval }
        let factor = pow(2.0, Double(min(consecutiveFailures, 6)))
        return min(Self.maxBackoff, max(refreshInterval, refreshInterval * factor))
    }

    private func reschedule() {
        loop?.cancel()
        loop = Task { [weak self] in
            guard let self else { return }
            if let grace = self.wakeGraceUntil {
                let remaining = grace.timeIntervalSince(self.clock())
                if remaining > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                }
                if Task.isCancelled || self.isPaused { return }
                if let currentGrace = self.wakeGraceUntil, currentGrace <= self.clock() {
                    self.wakeGraceUntil = nil
                }
            }
            while !Task.isCancelled && !self.isPaused {
                await self.performRefresh()
                if Task.isCancelled || self.isPaused { break }
                let delay = self.nextDelay
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    // MARK: Refresh

    /// Manual and automatic refreshes share this path. Overlapping calls are ignored.
    func refresh() async {
        await performRefresh()
    }

    private func performRefresh() async {
        guard !refreshing else { return }
        refreshing = true
        let svc = service
        let task = Task<Void, Never> { [weak self] in
            let result = await svc.fetch()
            guard let self else { return }
            self.applyResult(result)
        }
        inFlightRefresh = task
        await task.value
    }

    private func applyResult(_ result: Result<UsageReport, UsageError>) {
        defer {
            refreshing = false
            inFlightRefresh = nil
        }
        if Task.isCancelled { return }
        switch result {
        case .success(let r):
            report = r
            lastSuccess = clock()
            lastError = nil
            consecutiveFailures = 0
            updateAlert(for: r)
        case .failure(.cancelled):
            break
        case .failure(let e):
            lastError = e
            consecutiveFailures += 1
        }
    }

    func refreshNow() {
        wakeGraceUntil = nil
        Task { await refresh() }
    }

    /// Plays a sound once when the primary bucket crosses 80% and once more at 95%.
    private func updateAlert(for r: UsageReport) {
        guard let bucket = r.primaryBucket(mode: menuBarMode) else { return }
        let level = AlertLevel(percentUsed: bucket.percentUsed)
        if level > announcedLevel, soundAlerts { playAlert(level) }
        announcedLevel = level
    }

    // MARK: Derived state

    var primaryBucket: UsageBucket? {
        report?.primaryBucket(mode: menuBarMode)
    }

    /// Cached data is stale if the latest refresh failed, it is too old, or the primary reset time has passed.
    func isStale(at now: Date = Date()) -> Bool {
        guard report != nil, let lastSuccess else { return false }
        if lastError != nil { return true }
        if now.timeIntervalSince(lastSuccess) > max(refreshInterval * 3, 180) { return true }
        if let reset = primaryBucket?.resetDate, reset < now { return true }
        return false
    }

    /// Level used to tint the menu bar title; `.normal` when coloring is off or there is no data.
    var titleAlertLevel: AlertLevel {
        guard colorAlerts, let bucket = primaryBucket else { return .normal }
        return AlertLevel(percentUsed: bucket.percentUsed)
    }

    func percent(for bucket: UsageBucket) -> Int {
        showRemaining ? bucket.percentRemaining : bucket.percentUsed
    }

    func menuBarTitle(at now: Date = Date()) -> String {
        guard let bucket = primaryBucket else { return "G: ?%" }
        let base = "G: \(percent(for: bucket))%"
        return isStale(at: now) ? base + " ⚠︎" : base
    }

    func accessibilityTitle(at now: Date = Date()) -> String {
        guard let bucket = primaryBucket else { return "Gemini usage unavailable" }
        let p = percent(for: bucket)
        let kind = showRemaining ? "remaining" : "used"
        let label = Formatting.windowTitle(for: bucket).lowercased()
        return "Gemini \(label): \(p) percent \(kind)" + (isStale(at: now) ? ", data may be out of date" : "")
    }
}
