import SwiftUI
import AppKit
import ServiceManagement

@main
struct GeminiBarLimitApp: App {
    @StateObject private var store = UsageStore(service: GeminiUsageService(), playAlert: AlertSound.play)
    @StateObject private var login = LaunchAtLogin()
    @StateObject private var lifecycle = SystemLifecycle()
    @StateObject private var updater = AppUpdater()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(store: store, login: login, updater: updater)
        } label: {
            MenuBarLabel(store: store, updater: updater)
                .task {
                    lifecycle.start(store: store)
                    store.start()
                    updater.start { store.isPaused }
                }
        }
    }
}

struct MenuContent: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var login: LaunchAtLogin
    @ObservedObject var updater: AppUpdater

    var body: some View {
        let now = Date()
        Text(headerText(now))
        if let report = store.report {
            ForEach(Array(report.groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider() }
                Text(group.name)
                if let models = Formatting.modelsList(from: group.description) {
                    Text("   \(models)")
                }
                ForEach(group.buckets) { bucket in
                    bucketRows(bucket, now: now)
                }
            }
        }
        if let err = store.lastError {
            Divider()
            Text(err.message)
        }
        Divider()
        Button(store.refreshing ? "Refreshing…" : "Refresh now") { store.refreshNow() }
            .keyboardShortcut("r")
            .disabled(store.refreshing)
        Toggle("Show remaining in menu bar", isOn: $store.showRemaining)
        Picker("Menu bar shows", selection: $store.menuBarMode) {
            ForEach(MenuBarMode.allCases, id: \.self) { mode in
                Text(mode.title).tag(mode)
            }
        }
        Menu("Alerts") {
            Toggle("Sound alert at 80% and 95%", isOn: $store.soundAlerts)
            Toggle("Color menu bar at 80% and 95%", isOn: $store.colorAlerts)
        }
        Toggle("Open at login", isOn: Binding(get: { login.isEnabled }, set: { login.set($0) }))
        if login.needsApproval {
            Button("Approve in System Settings → Login Items…") {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        if let e = login.lastError { Text(e) }
        Picker("Refresh every", selection: $store.refreshInterval) {
            Text("1 minute").tag(60.0)
            Text("5 minutes").tag(300.0)
            Text("10 minutes").tag(600.0)
        }
        Divider()
        if let release = updater.availableRelease {
            if updater.installing {
                Text("Installing v\(release.version.string)…")
            } else {
                Button(updateActionTitle(for: release)) {
                    Task { await updater.installAvailableUpdate() }
                }
            }
        }
        Button(updater.checking ? "Checking for updates…" : "Check for updates…") {
            Task { await updater.checkForUpdates(userInitiated: true) }
        }
        .disabled(updater.checking || updater.installing)
        Toggle("Automatically install updates", isOn: $updater.autoInstall)
        if let status = updater.statusMessage {
            Text(status)
        }
        Divider()
        Link("Open Antigravity plans", destination: URL(string: "https://antigravity.google/pricing")!)
        Link("Open Google One AI credits", destination: URL(string: "https://one.google.com/ai/credits")!)
        Divider()
        Text("v\(updater.currentVersion.string) · Unofficial · not affiliated with Google")
        Button("Quit GeminiBarLimit") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func updateActionTitle(for release: UpdateRelease) -> String {
        switch updater.installMode {
        case .selfReplace:
            return "Update to v\(release.version.string) & Relaunch"
        case .homebrew:
            return "Update v\(release.version.string) — Copy brew upgrade"
        case .manual:
            return "Update v\(release.version.string) — Open Release"
        }
    }

    private func headerText(_ now: Date) -> String {
        guard let t = store.lastSuccess else {
            return store.refreshing ? "GeminiBarLimit — loading…" : "GeminiBarLimit — no data yet"
        }
        let age = Formatting.relativeAge(of: t, now: now)
        return store.isStale(at: now)
            ? "GeminiBarLimit — STALE, last updated \(age)"
            : "GeminiBarLimit — updated \(age)"
    }

    @ViewBuilder
    private func bucketRows(_ bucket: UsageBucket, now: Date) -> some View {
        let primary = store.percent(for: bucket)
        let secondary = store.showRemaining ? bucket.percentUsed : bucket.percentRemaining
        let primaryLabel = store.showRemaining ? "remaining" : "used"
        let secondaryLabel = store.showRemaining ? "used" : "remaining"
        Text("\(Formatting.windowTitle(for: bucket)): \(primary)% \(primaryLabel)")
        Text("   \(secondary)% \(secondaryLabel)")
        if let r = Formatting.resetLine(for: bucket, now: now) {
            Text("   \(r)")
        }
    }
}

/// Menu bar title. Tinted text is drawn into a non-template image because the menu bar renders plain `Text` monochrome.
struct MenuBarLabel: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var updater: AppUpdater

    var body: some View {
        let baseTitle = store.menuBarTitle()
        let title = updater.availableRelease != nil ? baseTitle + " ↑" : baseTitle
        let a11y = store.accessibilityTitle() + (updater.availableRelease != nil ? ", update available" : "")
        Group {
            if let color = Self.color(for: store.titleAlertLevel) {
                Image(nsImage: Self.render(title, color: color))
            } else {
                Text(title)
            }
        }
        .accessibilityLabel(a11y)
    }

    static func color(for level: AlertLevel) -> NSColor? {
        switch level {
        case .normal: return nil
        case .warning: return NSColor(srgbRed: 0xFC / 255.0, green: 0xD7 / 255.0, blue: 0x57 / 255.0, alpha: 1) // #FCD757
        case .critical: return NSColor(srgbRed: 0xF4 / 255.0, green: 0x66 / 255.0, blue: 0x83 / 255.0, alpha: 1) // #F46683
        }
    }

    static func render(_ text: String, color: NSColor) -> NSImage {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuBarFont(ofSize: 0),
            .foregroundColor: color,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let image = NSImage(size: NSSize(width: ceil(size.width), height: ceil(size.height)), flipped: false) { rect in
            str.draw(in: rect)
            return true
        }
        image.isTemplate = false
        return image
    }
}

enum AlertSound {
    static func play(_ level: AlertLevel) {
        let name: NSSound.Name = level == .critical ? "Sosumi" : "Glass"
        NSSound(named: name)?.play()
    }
}
