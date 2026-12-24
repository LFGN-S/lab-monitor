import AppKit
import SwiftUI
@preconcurrency import UserNotifications

// MARK: - Root SwiftUI Shell

struct MainContentView: View {
    @Bindable var store: MonitorStore
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @FocusState private var focusedSection: SidebarSection?

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 178, ideal: 190, max: 230)
        } detail: {
            GeometryReader { geo in
                let zoom = min(CGFloat(100 + store.zoomStep * 10) / 100, max(1, geo.size.width / 480))
                let width = geo.size.width / zoom
                detailView(width: max(0, width - 40))
                    .frame(width: width, height: geo.size.height / zoom)
                    .scaleEffect(zoom, anchor: .topLeading)
            }
            .background(LFGN.paper)
        }
        .tint(LFGN.series)
        .navigationTitle(store.demoMode ? "Lab Monitor · Demo" : "Lab Monitor")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                liveStatusPill

                Button {
                    Task { await store.manualRefresh() }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 16, height: 16)
                    } else {
                        Label(store.zh ? "刷新" : "Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(store.isRefreshing)
                .help(store.zh ? "立即采样刷新 (⌘R)" : "Refresh telemetry now (⌘R)")
            }
        }
    }

    private var connectionInfo: String {
        let ms = store.state?.probeMs.map { "\($0) ms" } ?? "—"
        let interval = store.state?.intervalS.map { "\($0)s" } ?? "—"
        return "SSH \(ms) · \(store.zh ? "间隔" : "Poll") \(interval)"
    }

    private var liveStatusPill: some View {
        let zh = store.zh
        let (label, color, prominent): (String, Color, Bool) = {
            switch store.liveStatus {
            case .online:
                return (zh ? "在线" : "Online", LFGN.online, false)
            case .stale:
                return (zh ? "数据过期" : "Stale", LFGN.danger, true)
            case .offline:
                return (zh ? "已断开" : "Offline", LFGN.danger, true)
            case .connecting:
                return (zh ? "连接中" : "Connecting", LFGN.controlLine, false)
            }
        }()
        return StatusIndicator(text: label, color: color, prominent: prominent)
            .padding(.horizontal, 6)
            .help(connectionInfo)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        let zh = store.zh
        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(SidebarSection.allCases) { section in
                        let selected = section == store.selectedSection
                        Button {
                            focusedSection = nil
                            store.selectedSection = section
                        } label: {
                            sidebarRow(section, zh: zh)
                                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? LFGN.ink : LFGN.secondary)
                                .padding(.horizontal, 11)
                                .frame(height: 38)
                                .background(selected ? LFGN.selection : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focused($focusedSection, equals: section)
                        .focusEffectDisabled()
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(10)
            }
            Divider().opacity(0.5)

            sidebarFooter(zh: zh)
        }
        .background(LFGN.sidebar)
        .onChange(of: store.selectedSection) { focusedSection = nil }
    }

    private func sidebarRow(_ section: SidebarSection, zh: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: section.symbol)
                .foregroundStyle(section == store.selectedSection || focusedSection == section ? LFGN.series : LFGN.label)
                .frame(width: 20)
            Text(section.title(zh: zh))
            Spacer()
            switch section {
            case .workflows:
                if store.activeWorkflowCount > 0 {
                    Text("\(store.activeWorkflowCount)")
                        .font(.system(size: 12).weight(.semibold).monospacedDigit())
                        .foregroundStyle(store.hasWorkflowError ? .white : LFGN.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            store.hasWorkflowError ? LFGN.danger : LFGN.line,
                            in: Capsule()
                        )
                }
            case .storage:
                if store.diskAlertActive {
                    Circle()
                        .fill(LFGN.danger)
                        .frame(width: 7, height: 7)
                }
            default:
                EmptyView()
            }
        }
    }

    private func sidebarFooter(zh: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let snap = store.snapshot {
                HStack(spacing: 6) {
                    Text(snap.hostname)
                        .font(.system(size: 12).weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(snap.user)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .help(connectionInfo)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func detailView(width: CGFloat) -> some View {
        switch store.selectedSection {
        case .overview:
            OverviewView(store: store, width: width)
        case .workflows:
            WorkflowsView(store: store, width: width)
        case .trends:
            TrendsView(store: store, width: width)
        case .users:
            UsersView(store: store, width: width)
        case .storage:
            StorageView(store: store, width: width)
        }
    }
}

// MARK: - Native Menu Bar Summary View

final class MenuReadingsView: NSView {
    override var isFlipped: Bool { true }
    private var y: CGFloat = 4
    private let inset: CGFloat = 14
    private var right: CGFloat { bounds.width - inset }

    private func label(_ text: String, from x: CGFloat, to end: CGFloat,
                       trailing: Bool = false, color: NSColor = .labelColor,
                       size: CGFloat = 13, weight: NSFont.Weight = .regular) {
        let field = NSTextField(labelWithString: text)
        field.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.alignment = trailing ? .right : .left
        field.lineBreakMode = .byTruncatingTail
        field.frame = NSRect(x: x, y: y + 4, width: end - x, height: 19)
        addSubview(field)
    }

    private func row(_ symbol: String, _ text: String, _ value: String,
                     detail: String? = nil, warning: Bool = false) {
        let icon = NSImageView(frame: NSRect(x: inset, y: y + 5, width: 16, height: 16))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = warning ? .systemOrange : .secondaryLabelColor
        addSubview(icon)
        label(text, from: inset + 23, to: detail == nil ? 176 : 114)
        if let detail {
            label(detail, from: 114, to: right - 67, trailing: true, color: .secondaryLabelColor)
        }
        label(value, from: detail == nil ? 176 : right - 66, to: right,
              trailing: true, color: warning ? .systemRed : .labelColor, weight: .medium)
        y += 26
    }

    private func separator() {
        let line = NSBox(frame: NSRect(x: inset, y: y + 4, width: right - inset, height: 1))
        line.boxType = .separator
        addSubview(line)
        y += 11
    }

    init(_ snap: Snapshot, zh: Bool, demo: Bool) {
        super.init(frame: NSRect(x: 0, y: 0, width: 304, height: 1))
        let host = (demo ? "Demo · " : "") + snap.hostname
        label(host, from: inset, to: 192, weight: .semibold)
        label(Fmt.clock(snap.timestamp), from: 192, to: right, trailing: true, color: .secondaryLabelColor, size: 12)
        y += 24
        separator()
        let cpuVal = (snap.cpu.estimated == true ? "~" : "") + String(format: "%.1f%%", snap.cpu.effectiveBusyPct)
        row("cpu", zh ? "CPU 使用率" : "CPU usage", cpuVal)
        row("memorychip", zh ? "可用内存" : "Available RAM", Fmt.gib(snap.memory.freeGb))
        row(snap.disk.alert ? "exclamationmark.triangle.fill" : "internaldrive",
            zh ? "磁盘剩余" : "Disk free", Fmt.gib(snap.disk.freeGb), warning: snap.disk.alert)
        separator()
        let cards = snap.gpus ?? []
        if cards.isEmpty {
            row("square.grid.2x2", "GPU", zh ? "不可用" : "Unavailable")
        } else {
            for card in cards {
                let usage = card.utilPct.map { String(format: "%.0f%%", $0) } ?? "—"
                let vram = Fmt.mib(card.usedMib)
                row("square.grid.2x2", "GPU \(card.index)", usage, detail: (zh ? "显存 " : "VRAM ") + vram)
            }
        }
        separator()
        let count = snap.workflows?.count ?? 0
        row("point.3.connected.trianglepath.dotted", "Snakemake", zh ? "\(count) 个运行中" : "\(count) active")
        setFrameSize(NSSize(width: bounds.width, height: y + 2))
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - AppKit Delegate & Service Lifecycle

@MainActor
final class DesktopAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let demoMode = CommandLine.arguments.contains("--demo")
    var port: Int { demoMode ? 18756 : 8765 }
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)/")! }

    lazy var store = MonitorStore(baseURL: baseURL, demoMode: demoMode)
    var window: NSWindow!
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let service = Process()
    let resources = Bundle.main.resourceURL!
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects/lab-monitor")
    var quitting = false

    func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupStatusBar()
        setupWindow()
        showWindow()
        // Start with neutral focus while preserving explicit keyboard navigation.
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, !(window.firstResponder is NSTextView) else { return }
            window.makeFirstResponder(nil)
        }
        connectToService(attempt: 0)
    }

    @objc private func larger() { store.zoomStep = min(3, store.zoomStep + 1) }
    @objc private func smaller() { store.zoomStep = max(-1, store.zoomStep - 1) }
    @objc private func actualSize() { store.zoomStep = 0 }

    private func setupMainMenu() {
        let zh = store.zh
        let bar = NSMenu()
        func addMenu(_ title: String, _ items: [(String, Selector?, String)]) {
            let menu = NSMenu(title: title)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            for (label, action, key) in items {
                if label == "---" {
                    menu.addItem(.separator())
                } else {
                    let item = menu.addItem(withTitle: label, action: action, keyEquivalent: key)
                    if action == #selector(larger) || action == #selector(smaller) || action == #selector(actualSize) ||
                       action == #selector(refreshAction) ||
                       action == #selector(selectOverview) || action == #selector(selectWorkflows) ||
                       action == #selector(selectTrends) || action == #selector(selectUsers) ||
                       action == #selector(selectStorage) {
                        item.target = self
                    }
                }
            }
        }
        addMenu("Lab Monitor", [
            (zh ? "退出 Lab Monitor" : "Quit Lab Monitor", #selector(NSApplication.terminate(_:)), "q")
        ])
        addMenu(zh ? "编辑" : "Edit", [
            (zh ? "复制" : "Copy", #selector(NSText.copy(_:)), "c"),
            (zh ? "全选" : "Select All", #selector(NSText.selectAll(_:)), "a")
        ])
        addMenu(zh ? "显示" : "View", [
            (zh ? "放大" : "Zoom In", #selector(larger), "+"),
            (zh ? "缩小" : "Zoom Out", #selector(smaller), "-"),
            (zh ? "实际大小" : "Actual Size", #selector(actualSize), "0"),
            ("---", nil, ""),
            (zh ? "刷新" : "Refresh", #selector(refreshAction), "r"),
            ("---", nil, ""),
            (SidebarSection.overview.title(zh: zh), #selector(selectOverview), "1"),
            (SidebarSection.workflows.title(zh: zh), #selector(selectWorkflows), "2"),
            (SidebarSection.trends.title(zh: zh), #selector(selectTrends), "3"),
            (SidebarSection.users.title(zh: zh), #selector(selectUsers), "4"),
            (SidebarSection.storage.title(zh: zh), #selector(selectStorage), "5")
        ])
        addMenu(zh ? "窗口" : "Window", [
            (zh ? "关闭" : "Close", #selector(NSWindow.performClose(_:)), "w"),
            (zh ? "最小化" : "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        ])
        NSApplication.shared.mainMenu = bar
    }

    private func setupStatusBar() {
        statusItem.button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Lab Monitor")
        statusItem.button?.imagePosition = .imageOnly
        statusItem.isVisible = false
        store.onStateUpdated = { [weak self] state in
            self?.updateStatusMenu(state)
        }
    }

    private func setupWindow() {
        let hosting = NSHostingController(rootView: MainContentView(store: store))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.contentViewController = hosting
        win.title = demoMode ? "Lab Monitor · Demo" : "Lab Monitor"
        win.toolbarStyle = .unified
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 760, height: 520)

        if let screen = NSScreen.main {
            let size = screen.visibleFrame.size
            win.setContentSize(NSSize(width: min(1180, size.width - 80), height: min(780, size.height - 100)))
        }
        win.center()
        win.setFrameAutosaveName(demoMode ? "NativeDemo" : "NativeDashboard")
        self.window = win
    }

    @objc func openDashboardAction() { showWindow() }
    @objc func refreshAction() { Task { await store.manualRefresh() } }
    @objc func selectOverview() { store.selectedSection = .overview }
    @objc func selectWorkflows() { store.selectedSection = .workflows }
    @objc func selectTrends() { store.selectedSection = .trends }
    @objc func selectUsers() { store.selectedSection = .users }
    @objc func selectStorage() { store.selectedSection = .storage }

    private func updateStatusMenu(_ state: MonitorState?) {
        let zh = store.zh
        let menu = NSMenu()
        let summaryItem = NSMenuItem()

        if let state, state.ok, let snap = state.snapshot {
            let est = snap.cpu.estimated == true ? "~" : ""
            let cpuStr = est + String(format: "%.1f%%", snap.cpu.effectiveBusyPct)
            let low = snap.disk.alert
            statusItem.button?.toolTip = (state.demo ? "Demo · " : "") + "CPU " + cpuStr + (low ? (zh ? " · 磁盘空间不足" : " · Low disk space") : "")
            summaryItem.view = MenuReadingsView(snap, zh: zh, demo: state.demo)
        } else {
            let stale = state?.stale == true
            let message = stale ? (zh ? "数据过期" : "Stale data") : (zh ? "连接中断" : "Disconnected")
            statusItem.button?.toolTip = message
            let field = NSTextField(labelWithString: "  " + message)
            field.textColor = .systemRed
            field.frame = NSRect(x: 0, y: 0, width: 210, height: 24)
            summaryItem.view = field
        }

        menu.addItem(summaryItem)
        menu.addItem(.separator())
        let openItem = menu.addItem(
            withTitle: zh ? "打开监测面板" : "Open Dashboard",
            action: #selector(openDashboardAction),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: zh ? "退出 Lab Monitor" : "Quit Lab Monitor",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        statusItem.menu = menu
    }

    // MARK: - Service Discovery & Launch

    private func connectToService(attempt: Int) {
        let req = URLRequest(url: baseURL.appendingPathComponent("api/identity"), timeoutInterval: 1)
        URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            Task { @MainActor [weak self] in
                guard let self, !self.quitting else { return }
                if let data,
                   let identity = try? JSONDecoder().decode(IdentityResponse.self, from: data),
                   identity.app == "lab-monitor",
                   identity.demo == self.demoMode,
                   (identity.root == self.resources.path || identity.root == self.project.path) {
                    if identity.root == self.resources.path {
                        self.statusItem.isVisible = true
                    }
                    self.store.start()
                    return
                }
                guard error != nil, attempt < 200 else {
                    self.fail("Cannot verify Lab Monitor on port \(self.port).")
                    return
                }
                if attempt == 0 {
                    do { try self.startService() }
                    catch { self.fail(error.localizedDescription); return }
                }
                try? await Task.sleep(for: .milliseconds(200))
                self.connectToService(attempt: attempt + 1)
            }
        }.resume()
    }

    private func startService() throws {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true).appendingPathComponent("Lab Monitor")
        let folder = demoMode ? fm.temporaryDirectory.appendingPathComponent("LabMonitorDemo") : support
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = project.appendingPathComponent("lab_monitor.db")
        let db = !demoMode && fm.fileExists(atPath: legacy.path) ? legacy : folder.appendingPathComponent("lab_monitor.db")

        let bundledService = Bundle.main.executableURL!
            .deletingLastPathComponent()
            .appendingPathComponent("monitor-service")
        service.executableURL = bundledService
        var environment = ProcessInfo.processInfo.environment
        environment["LAB_MONITOR_LANGUAGE"] = store.zh ? "zh" : "en"
        service.environment = environment
        service.currentDirectoryURL = folder
        service.arguments = ["--port", String(port), "--db", db.path] + (demoMode ? ["--demo"] : [])
        service.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.quitting else { return }
                self.fail("The local monitoring service stopped.")
            }
        }
        if !demoMode { routeNotifications() }
        try service.run()
    }

    private func routeNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let pipe = Pipe()
        service.standardOutput = pipe
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            let reader = pipe.fileHandleForReading
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { return }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 10) {
                    let line = pending.prefix(upTo: end)
                    pending.removeSubrange(...end)
                    guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: String],
                          let text = event["notification"] else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = "Lab Monitor"
                    content.body = text
                    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                    center.requestAuthorization(options: [.alert]) { allowed, _ in
                        if allowed { center.add(request) }
                    }
                }
            }
        }
        center.requestAuthorization(options: [.alert]) { _, error in
            if let error { NSLog("Notification authorization failed: %@", error.localizedDescription) }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler complete: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        complete([.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler complete: @escaping () -> Void
    ) {
        Task { @MainActor in
            self.showWindow()
            complete()
        }
    }

    private func fail(_ reason: String) {
        guard !quitting else { return }
        quitting = true
        let alert = NSAlert()
        alert.messageText = "Lab Monitor"
        alert.informativeText = reason
        alert.runModal()
        NSApplication.shared.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        quitting = true
        store.stop()
        if service.isRunning { service.terminate() }
    }
}

// MARK: - Entrypoint

@main
enum LabMonitorNativeApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = DesktopAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
