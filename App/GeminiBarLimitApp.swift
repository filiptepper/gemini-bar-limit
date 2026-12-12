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
        .menuBarExtraStyle(.window)
    }
}

struct MenuContent: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var login: LaunchAtLogin
    @ObservedObject var updater: AppUpdater

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 10) {
            headerRow(now)

            if let report = store.report {
                ForEach(report.groups) { group in
                    groupCard(group, now: now)
                }
            } else {
                Text(store.refreshing ? "Loading usage…" : "No usage data yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }

            if let err = store.lastError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .font(.caption)
                    Text(err.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.yellow.opacity(0.10)))
            }

            if let release = updater.availableRelease {
                if updater.installing {
                    Text("Installing v\(release.version.string)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        Task { await updater.installAvailableUpdate() }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.down.circle.fill")
                            Text(updateActionTitle(for: release))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if let status = updater.statusMessage {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()

            footerRow
        }
        .padding(12)
        .frame(width: 280)
    }

    @ViewBuilder
    private func headerRow(_ now: Date) -> some View {
        HStack(alignment: .center) {
            Text(statusSubtitle(now))
                .font(.caption)
                .foregroundStyle(store.isStale(at: now) ? .orange : .secondary)
            Spacer()
            Button {
                store.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r")
            .disabled(store.refreshing)
            .help("Refresh now (⌘R)")
        }
    }

    @ViewBuilder
    private func groupCard(_ group: UsageGroup, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(group.buckets) { bucket in
                bucketRow(bucket, now: now)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func bucketRow(_ bucket: UsageBucket, now: Date) -> some View {
        let primary = store.percent(for: bucket)
        let primaryLabel = store.showRemaining ? "remaining" : "used"

        VStack(alignment: .leading, spacing: 4) {
            Text("\(Formatting.windowTitle(for: bucket)): \(primary)% \(primaryLabel)")
                .font(.subheadline.weight(.medium))

            UsageProgressBar(fraction: Double(primary) / 100.0, gradient: barGradient(for: bucket))

            if let reset = Formatting.resetLine(for: bucket, now: now) {
                Text(reset)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footerRow: some View {
        HStack {
            Menu {
                Toggle("Show remaining in menu bar", isOn: $store.showRemaining)
                Picker("Menu bar shows", selection: $store.menuBarMode) {
                    ForEach(MenuBarMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("Refresh every", selection: $store.refreshInterval) {
                    Text("1 minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                    Text("10 minutes").tag(600.0)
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
                Divider()
                Button(updater.checking ? "Checking for updates…" : "Check for updates…") {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .disabled(updater.checking || updater.installing)
                Toggle("Automatically install updates", isOn: $updater.autoInstall)
                Divider()
                Link("Open Antigravity plans", destination: URL(string: "https://antigravity.google/pricing")!)
                Link("Open Google One AI credits", destination: URL(string: "https://one.google.com/ai/credits")!)
                Divider()
                Text("GeminiBarLimit v\(updater.currentVersion.string) · Unofficial")
            } label: {
                Label("Settings", systemImage: "gearshape")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                .keyboardShortcut("q")
        }
    }

    private func barGradient(for bucket: UsageBucket) -> LinearGradient {
        let level = AlertLevel(percentUsed: bucket.percentUsed)
        let colors: [Color]
        switch level {
        case .critical:
            colors = [Color(red: 0.96, green: 0.40, blue: 0.51), Color(red: 0.90, green: 0.24, blue: 0.39)]
        case .warning:
            colors = [Color(red: 0.99, green: 0.84, blue: 0.34), Color(red: 0.95, green: 0.68, blue: 0.22)]
        case .normal:
            if bucket.window.lowercased() == "5h" {
                colors = [Color(red: 0.24, green: 0.88, blue: 0.62), Color(red: 0.29, green: 0.78, blue: 0.96)]
            } else {
                colors = [Color(red: 0.29, green: 0.78, blue: 0.96), Color(red: 0.37, green: 0.55, blue: 1.0)]
            }
        }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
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

    private func statusSubtitle(_ now: Date) -> String {
        guard let t = store.lastSuccess else {
            return store.refreshing ? "Loading…" : "GeminiBarLimit"
        }
        let age = Formatting.relativeAge(of: t, now: now)
        return store.isStale(at: now) ? "Stale · updated \(age)" : "Updated \(age)"
    }
}

struct UsageProgressBar: View {
    let fraction: Double
    let gradient: LinearGradient

    var body: some View {
        let clamped = min(1.0, max(0.0, fraction))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(gradient)
                    .frame(width: clamped > 0 ? max(6, geo.size.width * clamped) : 0)
            }
        }
        .frame(height: 6)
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
