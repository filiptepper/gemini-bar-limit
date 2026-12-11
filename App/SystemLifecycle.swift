import Foundation
import AppKit
import Network

/// Pauses usage polling during macOS sleep, screen sleep (Dark Wake), screen lock,
/// and offline network states, adding a wake settle delay before resuming.
@MainActor
final class SystemLifecycle: ObservableObject {
    private var started = false
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var monitor: NWPathMonitor?
    private let networkQueue = DispatchQueue(label: "dev.local.geminibarlimit.network")

    deinit {
        let ws = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { ws.removeObserver(token) }
        let dist = DistributedNotificationCenter.default()
        for token in distributedTokens { dist.removeObserver(token) }
        monitor?.cancel()
    }

    func start(store: UsageStore) {
        guard !started else { return }
        started = true

        let ws = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak store] _ in
                Task { @MainActor in store?.pause(reason: .systemSleep) }
            }
        )
        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak store] _ in
                Task { @MainActor in store?.resume(reason: .systemSleep, settleDelay: 15) }
            }
        )
        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak store] _ in
                Task { @MainActor in store?.pause(reason: .screenSleep) }
            }
        )
        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak store] _ in
                Task { @MainActor in store?.resume(reason: .screenSleep, settleDelay: 5) }
            }
        )

        let dist = DistributedNotificationCenter.default()
        distributedTokens.append(
            dist.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak store] _ in
                Task { @MainActor in store?.pause(reason: .screenLocked) }
            }
        )
        distributedTokens.append(
            dist.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak store] _ in
                Task { @MainActor in store?.resume(reason: .screenLocked, settleDelay: 5) }
            }
        )

        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak store] path in
            let satisfied = (path.status == .satisfied)
            Task { @MainActor [weak store] in
                guard let store else { return }
                if !satisfied {
                    store.pause(reason: .offline)
                } else {
                    let wasOffline = store.pauseReasons.contains(.offline)
                    store.resume(reason: .offline, settleDelay: wasOffline ? 5 : 0)
                }
            }
        }
        pathMonitor.start(queue: networkQueue)
        monitor = pathMonitor
    }
}
