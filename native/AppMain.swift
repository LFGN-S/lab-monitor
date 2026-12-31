import AppKit
import Network
import SwiftUI
@preconcurrency import UserNotifications

// MARK: - Root SwiftUI Shell

struct MainContentView: View {
    @Bindable var store: MonitorStore
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var workflowInspection = RowInspection()

    // Resolve the selected run against the latest sample, never a reused PID.
    private var inspectedWorkflow: WorkflowInfo? {
        guard store.selectedSection == .workflows, store.taskView == .current,
              let id = workflowInspection.expanded.first else { return nil }
        return (store.currentTasks?.workflows ?? store.snapshot?.workflows ?? []).first { $0.id == id }
    }

    var body: some View {
        let workflow = inspectedWorkflow
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 184, ideal: 224, max: 272)
        } detail: {
            GeometryReader { geo in
                let zoom = min(CGFloat(100 + store.zoomStep * 10) / 100, max(1, geo.size.width / 480))
                let width = max(0, geo.size.width / zoom)
                Group {
                    if store.profile == nil && !store.isConnecting {
                        let empty = store.preferences.profiles.isEmpty
                        ContentUnavailableView {
                            Label(empty ? (store.zh ? "添加服务器" : "Add a server") :
                                    (store.zh ? "选择服务器" : "Select a server"), systemImage: "server.rack")
                        } description: {
                            Text(store.connectionError ?? (empty ? (store.zh ? "通过 SSH 连接 Linux 主机" : "Connect to a Linux host over SSH") :
                                    (store.zh ? "在侧栏左下角选择要监控的服务器。" : "Choose a server at the bottom of the sidebar.")))
                        } actions: {
                            Button(store.zh ? "打开设置" : "Open Settings") { store.openSettings?(.servers) }
                                .modifier(ClickPointer())
                        }
                    } else {
                        detailView(width: max(0, width - 2 * LFGN.contentInset)).id(store.session)
                    }
                }
                    .frame(width: width, height: max(0, geo.size.height / zoom))
                    .scaleEffect(zoom, anchor: .topLeading)
            }
            .background(LFGN.paper)
        }
        .disabled(workflow != nil)
        .accessibilityHidden(workflow != nil)
        .overlay {
            if let workflow {
                WorkflowInspector(store: store, workflow: workflow) { workflowInspection.refresh([]) }
                    .id(workflow.id)
            }
        }
        .onChange(of: store.session) { workflowInspection = RowInspection() }
        .onChange(of: store.selectedSection) {
            if store.selectedSection != .workflows { workflowInspection = RowInspection() }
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
                .modifier(ClickPointer())
                .disabled(store.isRefreshing || store.profile == nil || store.isConnecting)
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
            case .localError:
                return (zh ? "本地数据异常" : "Local data error", LFGN.danger, true)
            case .connecting:
                return (zh ? "连接中" : "Connecting", LFGN.controlLine, false)
            case .unconfigured:
                return (zh ? "未选择服务器" : "No server selected", LFGN.controlLine, false)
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
            VStack(spacing: 6) {
                ForEach(SidebarSection.allCases) { section in
                    let selected = section == store.selectedSection
                    Button {
                        store.selectedSection = section
                    } label: {
                        sidebarRow(section, zh: zh)
                            .font(.system(size: 14, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? LFGN.ink : LFGN.secondary)
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                            .background(selected ? LFGN.selection : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(InteractiveStyle())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 14)
            .frame(maxHeight: .infinity, alignment: .top)
            Divider().opacity(0.5)

            sidebarFooter(zh: zh)
        }
        .background(LFGN.sidebar)
    }

    private func sidebarRow(_ section: SidebarSection, zh: Bool) -> some View {
        HStack(spacing: 0) {
            Image(systemName: section.symbol)
                .foregroundStyle(section == store.selectedSection ? LFGN.series : LFGN.label)
                .frame(width: 20)
                .padding(.trailing, 10)
            Text(section.title(zh: zh))
                .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.9)
            Spacer(minLength: 4)
            switch section {
            case .workflows:
                let summary = store.workflowSummary
                let other = store.snapshot?.otherCount ?? 0
                if summary.total > 0 || other > 0 {
                    let counts = summary.counts(zh, independent: other)
                    let detail = summary.hasWarning ? counts + " · " + summary.issueDescription(zh) : counts
                    HStack(spacing: 5) {
                        if summary.hasWarning {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11)).foregroundStyle(LFGN.warning)
                                .accessibilityHidden(true)
                        }
                        if summary.total > 0 {
                            Text(String(summary.total))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(LFGN.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(LFGN.ink.opacity(0.08), in: Capsule())
                        } else {
                            Circle().fill(LFGN.muted).frame(width: 7, height: 7)
                        }
                    }
                    .fixedSize()
                    .help(detail)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(detail)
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
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Menu {
                    ForEach(store.preferences.profiles) { server in
                        Button {
                            store.select(server.id)
                        } label: {
                            if server.id == store.profile?.id { Label(server.title, systemImage: "checkmark") }
                            else { Text(server.title) }
                        }
                    }
                    Divider()
                    Button(zh ? "管理服务器…" : "Manage Servers…") { store.openSettings?(.servers) }
                } label: {
                    Label(store.profile?.title ?? (zh ? "服务器" : "Servers"), systemImage: "server.rack")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton).modifier(ClickPointer()).menuIndicator(.visible)
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(store.snapshot.map { "\($0.user)@\($0.hostname)" } ?? store.profile?.host ?? "—")
                    .font(.system(size: 12)).foregroundStyle(LFGN.label).lineLimit(1).truncationMode(.middle)
            }.help(connectionInfo)
            Button { store.openSettings?(.general) } label: {
                Image(systemName: "gearshape").font(.system(size: 16))
                    .foregroundStyle(LFGN.secondary).frame(width: 28, height: 28)
            }.buttonStyle(InteractiveStyle()).help(zh ? "设置 (⌘,)" : "Settings (⌘,)")
                .accessibilityLabel(zh ? "设置" : "Settings")
        }.padding(.horizontal, 18).padding(.vertical, 16)
    }

    @ViewBuilder
    private func detailView(width: CGFloat) -> some View {
        switch store.selectedSection {
        case .overview:
            OverviewView(store: store, width: width)
        case .workflows:
            WorkflowsView(store: store, width: width, inspection: $workflowInspection)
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
    private var separators: [CGFloat] = []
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
        field.frame = NSRect(x: x, y: y + 4, width: max(0, end - x), height: 19)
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
        separators.append(y + 4)
        y += 11
    }

    // Draw thin rules without giving a full NSBox a one-point layout.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.separatorColor.setFill()
        for top in separators {
            NSRect(x: inset, y: top, width: max(0, right - inset), height: 1).fill()
        }
    }

    init(_ snap: Snapshot, zh: Bool, demo: Bool, profile: String?, stale: Bool) {
        super.init(frame: NSRect(x: 0, y: 0, width: 304, height: 200))
        let host = demo ? "Demo · \(snap.hostname)" : (profile ?? snap.hostname)
        let timestamp = stale ? (zh ? "过期 · " : "Stale · ") + Fmt.stamp(snap.timestamp) : Fmt.clock(snap.timestamp)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let stampWidth = ceil((timestamp as NSString).size(withAttributes: [.font: font]).width)
        let split = max(inset + 64, min(204, right - stampWidth - 6))
        label(host, from: inset, to: split - 4, weight: .semibold)
        label(timestamp, from: split, to: right, trailing: true,
              color: stale ? .systemRed : .secondaryLabelColor, size: 12)
        y += 24
        separator()
        let cpuVal = (snap.cpu.estimated == true ? "~" : "") + String(format: "%.1f%%", snap.cpu.busyPct)
        row("cpu", zh ? "CPU 使用率" : "CPU usage", cpuVal)
        row("memorychip", zh ? "已用内存" : "Memory used", Fmt.gib(snap.memory.usedGb))
        row(snap.disk.alert ? "exclamationmark.triangle.fill" : "internaldrive",
            zh ? "磁盘剩余" : "Disk free", snap.disk.available == false ? "—" : Fmt.gib(snap.disk.freeGb), warning: snap.disk.alert)
        separator()
        let cards = snap.gpus ?? []
        if let issue = gpuIssue(snap.gpuStatus, zh) {
            label(issue, from: inset, to: right, color: .systemOrange)
            y += 26
        } else if cards.count > 4 {
            let usage = cards.compactMap(\.utilPct)
            let average = usage.isEmpty ? nil : usage.reduce(0, +) / Double(usage.count)
            let memory = cards.compactMap(\.usedMib)
            row("square.grid.2x2", zh ? "\(cards.count) 卡平均利用率" : "\(cards.count) GPUs · avg usage", Fmt.pct(average))
            row("memorychip", zh ? "显存占用合计" : "Total VRAM used",
                memory.count == cards.count ? Fmt.mib(memory.reduce(0, +)) : "—")
        } else {
            for card in cards {
                let usage = card.utilPct.map { String(format: "%.0f%%", $0) } ?? "—"
                let vram = Fmt.mib(card.usedMib)
                row("square.grid.2x2", "GPU \(card.index)", usage, detail: (zh ? "显存 " : "VRAM ") + vram)
            }
        }
        if !cards.isEmpty || gpuIssue(snap.gpuStatus, zh) != nil { separator() }
        let summary = WorkflowSummary(snap.workflows ?? [])
        row("point.3.connected.trianglepath.dotted", zh ? "工作流" : "Workflows", summary.activeLabel(zh))
        if summary.hasWarning {
            let icon = NSImageView(frame: NSRect(x: inset, y: y + 4, width: 15, height: 15))
            icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            icon.contentTintColor = NSColor(LFGN.warning)
            addSubview(icon)
            label(summary.issueDescription(zh), from: inset + 23, to: right,
                  color: NSColor(LFGN.warning), size: 12, weight: .medium)
            y += 23
        }
        row("terminal", zh ? "独立进程" : "Other processes",
            snap.otherCount.map { zh ? "\($0) 个活跃" : "\($0) active" } ?? "—")
        setFrameSize(NSSize(width: bounds.width, height: y + 2))
    }

    required init?(coder: NSCoder) { fatalError() }
}

// AppKit can focus either a toolbar item's host or a SwiftUI child of that host.
// Leave the responder chain and native text editing in the dashboard alone.
private final class DashboardWindow: NSWindow {
    private let toolbarFocus = CALayer()

    private func toolbarView(for responder: NSResponder?) -> NSView? {
        guard let view = responder as? NSView, !(view is NSText) else { return nil }
        return toolbar?.visibleItems?.lazy.compactMap(\.view).first { view.isDescendant(of: $0) }
    }

    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let item = toolbarView(for: responder)
        if let item {
            item.focusRingType = .none
            (responder as? NSView)?.focusRingType = .none
        }
        guard super.makeFirstResponder(responder) else { return false }
        toolbarFocus.removeFromSuperlayer()
        if let item, firstResponder === responder, let event = NSApp.currentEvent,
           event.type == .keyDown, !event.modifierFlags.contains(.command) {
            let y = item.isFlipped ? item.bounds.maxY - 5 : item.bounds.minY + 3
            toolbarFocus.frame = CGRect(x: item.bounds.midX - 7, y: y, width: 14, height: 2)
            toolbarFocus.cornerRadius = 1
            toolbarFocus.backgroundColor = NSColor(LFGN.series).cgColor
            item.layer?.addSublayer(toolbarFocus)
        }
        return true
    }

    @discardableResult
    func leaveToolbar() -> Bool {
        toolbarView(for: firstResponder) != nil && makeFirstResponder(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}", leaveToolbar() {
            return
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        leaveToolbar()
        super.resignKey()
    }
}

// MARK: - AppKit Delegate & Service Lifecycle

@MainActor
final class DesktopAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation, UNUserNotificationCenterDelegate {
    let demoMode = CommandLine.arguments.contains("--demo")
    lazy var store = MonitorStore(demoMode: demoMode)
    var settingsWindow: NSWindow?
    private var lastNotice: [String: Date] = [:]
    private var completions: CompletionBatch?
    private var completionTimer: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()
    private var lastPath: String?
    private var recovery: Task<Void, Never>?
    private var lastResume = Date.distantPast
    private var symbolName = ""
    private lazy var window = makeWindow()
    private var menuOnly = false
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let statusMenu = NSMenu()
    private let readings = NSMenuItem()
    private let openItem = NSMenuItem(title: "Open Dashboard", action: #selector(openDashboardAction), keyEquivalent: "")
    private let refreshItem = NSMenuItem(title: "", action: #selector(refreshAction), keyEquivalent: "")
    private let issueItem = NSMenuItem(title: "", action: #selector(showIssue), keyEquivalent: "")
    private let switchItem = NSMenuItem()
    private let quitItem = NSMenuItem(title: "Quit Lab Monitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    private var menuDirty = true
    private var focusMonitor: Any?

    func showWindow() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if menuOnly {
            menuOnly = false
            applyPreferences()
        }
        let firstOpen = !window.isVisible
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        store.dashboardVisible = true
        NSApplication.shared.activate(ignoringOtherApps: true)
        if firstOpen {
            DispatchQueue.main.async { [weak window] in
                guard let window, !(window.firstResponder is NSTextView) else { return }
                window.makeFirstResponder(nil)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Read the launch event here, before AppKit handles another event.
        if let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication {
            let reason = event.paramDescriptor(forKeyword: keyAEPropData)
            menuOnly = reason?.enumCodeValue == keyAELaunchedAsLogInItem ||
                event.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem)?.booleanValue == true
        }
        // Track navigation inside this app, including sheets and popovers. Never
        // take focus from an editor or consume a click while hiding a cue.
        focusMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
            if event.type == .keyDown {
                if !event.modifierFlags.contains(.command), let key = event.specialKey,
                   [.tab, .backTab, .leftArrow, .rightArrow, .upArrow, .downArrow].contains(key) {
                    KeyboardNavigation.shared.active = true
                }
            } else {
                KeyboardNavigation.shared.active = false
                (event.window as? DashboardWindow)?.leaveToolbar()
            }
            return event
        }
        setupStatusBar()
        store.dashboardVisible = !menuOnly
        if !menuOnly { showWindow() }
        store.openSettings = { [weak self] destination in
            guard let self, !self.menuOnly else { return }
            self.settings(servers: destination == .servers)
        }
        store.onPreferences = { [weak self] in self?.applyPreferences() }
        store.onEvent = { [weak self] message in self?.notify(message) }
        applyPreferences()
        store.start()
        if !demoMode {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                name: NSWorkspace.didWakeNotification, object: nil)
            pathMonitor.pathUpdateHandler = { [weak self] path in
                let available = path.status == .satisfied
                let next = available ? path.availableInterfaces.filter { path.usesInterfaceType($0.type) }
                    .map(\.name).sorted().joined(separator: ",") : "offline"
                Task { @MainActor in
                    guard let self else { return }
                    defer { self.lastPath = next }
                    if available, let previous = self.lastPath, previous != next { self.recover() }
                }
            }
            pathMonitor.start(queue: DispatchQueue(label: "monitor.network"))
        }
    }

    @objc private func didWake(_ note: Notification) { recover() }

    private func recover() {
        store.checkFreshness()
        recovery?.cancel()
        let session = store.session
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, self.store.session == session, self.store.state?.paused != true,
                  Date().timeIntervalSince(self.lastResume) > 5 else { return }
            self.lastResume = Date()
            self.store.resumeMonitoring()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item === refreshItem { return store.profile != nil && !store.isConnecting && !store.isRefreshing }
        if item.menu === statusMenu || item.action == #selector(settingsAction) ||
            item.action == #selector(switchServer(_:)) { return true }
        guard NSApp.keyWindow == nil || NSApp.keyWindow === window else { return false }
        if item.action == #selector(refreshAction) {
            return store.profile != nil && !store.isConnecting && !store.isRefreshing
        }
        return true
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
                    if key == "=" {
                        item.isHidden = true
                        item.allowsKeyEquivalentWhenHidden = true
                    }
                    if action == #selector(settingsAction) || action == #selector(larger) || action == #selector(smaller) || action == #selector(actualSize) ||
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
            (zh ? "设置…" : "Settings…", #selector(settingsAction), ","),
            ("---", nil, ""),
            (zh ? "退出 Lab Monitor" : "Quit Lab Monitor", #selector(NSApplication.terminate(_:)), "q")
        ])
        addMenu(zh ? "编辑" : "Edit", [
            (zh ? "撤销" : "Undo", Selector(("undo:")), "z"),
            (zh ? "重做" : "Redo", Selector(("redo:")), "Z"),
            ("---", nil, ""),
            (zh ? "剪切" : "Cut", #selector(NSText.cut(_:)), "x"),
            (zh ? "复制" : "Copy", #selector(NSText.copy(_:)), "c"),
            (zh ? "粘贴" : "Paste", #selector(NSText.paste(_:)), "v"),
            (zh ? "全选" : "Select All", #selector(NSText.selectAll(_:)), "a")
        ])
        addMenu(zh ? "显示" : "View", [
            (zh ? "放大" : "Zoom In", #selector(larger), "+"),
            (zh ? "放大" : "Zoom In", #selector(larger), "="),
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
        statusItem.isVisible = menuOnly || store.preferences.menu
        statusMenu.addItem(readings)
        statusMenu.addItem(.separator())
        openItem.target = self
        statusMenu.addItem(openItem)
        for item in [issueItem, refreshItem, switchItem] {
            item.target = self
            statusMenu.addItem(item)
        }
        statusMenu.addItem(.separator())
        statusMenu.addItem(quitItem)
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        store.onStateUpdated = { [weak self] state in
            self?.updateStatusTip(state)
        }
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: MainContentView(store: store))
        let initialSize = NSSize(width: 1260, height: 780)
        let win = DashboardWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.contentViewController = hosting
        win.delegate = self
        win.title = demoMode ? "Lab Monitor · Demo" : "Lab Monitor"
        win.toolbarStyle = .unified
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 760, height: 520)

        if let screen = NSScreen.main {
            let size = screen.visibleFrame.size
            win.setContentSize(NSSize(width: max(win.minSize.width, min(initialSize.width, size.width - 80)),
                                      height: max(win.minSize.height, min(initialSize.height, size.height - 100))))
        }
        win.center()
        win.setFrameAutosaveName(demoMode ? "NativeDemo" : "NativeDashboard")
        return win
    }

    @objc func openDashboardAction() { showWindow() }
    @objc func refreshAction() { Task { await store.manualRefresh() } }
    @objc private func switchServer(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID,
           store.preferences.profiles.contains(where: { $0.id == id }) { store.select(id) }
    }
    @objc private func showIssue() {
        showWindow()
        if store.liveStatus != .online || store.state?.storageError != nil {
            store.selectedSection = .overview
        } else if let task = store.snapshot?.workflows?.first(where: { $0.hasWarning }) {
            store.openCurrent(task.id)
        } else { store.selectedSection = .storage }
    }
    @objc func selectOverview() { store.selectedSection = .overview }
    @objc func selectWorkflows() { store.selectedSection = .workflows }
    @objc func selectTrends() { store.selectedSection = .trends }
    @objc func selectUsers() { store.selectedSection = .users }
    @objc func selectStorage() { store.selectedSection = .storage }

    private func updateStatusTip(_ state: MonitorState?) {
        menuDirty = true
        let zh = store.zh
        let issue = store.workflowSummary.hasWarning || store.diskAlertActive
        let symbol: String
        switch store.liveStatus {
        case .offline, .stale: symbol = "wifi.slash"
        case .localError: symbol = "exclamationmark.triangle"
        case .online where store.state?.storageError != nil: symbol = "externaldrive.badge.exclamationmark"
        case .online where issue: symbol = "exclamationmark.triangle"
        default: symbol = "waveform.path.ecg"
        }
        if symbol != symbolName {
            symbolName = symbol
            statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Lab Monitor")
                ?? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Lab Monitor")
        }
        let text = store.preferences.compactMenu && store.liveStatus == .online
            ? store.snapshot.map { " " + Fmt.pct($0.cpu.busyPct) } ?? "" : ""
        if statusItem.button?.title != text {
            statusItem.length = text.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
            statusItem.button?.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
            statusItem.button?.title = text
        }
        let message: String
        if let snap = store.snapshot {
            let stale = store.liveStatus != .online
            let demo = store.state?.demo == true
            let est = snap.cpu.estimated == true ? "~" : ""
            let cpuStr = est + String(format: "%.1f%%", snap.cpu.busyPct)
            let low = snap.disk.alert
            message = stale
                ? (zh ? "数据过期 · " : "Stale · ") + Fmt.stamp(snap.timestamp)
                : (demo ? "Demo · " : "") + "CPU " + cpuStr + (low ? (zh ? " · 磁盘空间不足" : " · Low disk space") : "")
        } else {
            switch store.liveStatus {
            case .unconfigured:
                message = store.preferences.profiles.isEmpty ? (zh ? "未配置服务器" : "No server configured") : (zh ? "未选择服务器" : "No server selected")
            case .connecting: message = zh ? "正在连接…" : "Connecting…"
            case .stale: message = zh ? "数据过期" : "Stale data"
            case .localError: message = zh ? "无法打开本地数据" : "Local data unavailable"
            default:
                if state?.paused == true { message = zh ? "已暂停重试" : "Retries paused" }
                else if state?.retry != nil { message = zh ? "连接中断，等待重试" : "Disconnected · Retry pending" }
                else { message = zh ? "连接中断" : "Disconnected" }
            }
        }
        var tip = message
        if store.liveStatus == .online {
            if store.state?.storageError != nil { tip += zh ? " · 历史保存异常" : " · History warning" }
            if store.workflowSummary.hasWarning { tip += " · " + store.workflowSummary.issueDescription(zh) }
        }
        if statusItem.button?.toolTip != tip { statusItem.button?.toolTip = tip }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu, menuDirty else { return }
        menuDirty = false
        let zh = store.zh
        openItem.title = zh ? "打开监测面板" : "Open Dashboard"
        refreshItem.title = zh ? "立即刷新" : "Refresh Now"
        issueItem.isHidden = store.profile == nil || store.liveStatus == .connecting ||
            (store.liveStatus == .online && !store.diskAlertActive && !store.workflowSummary.hasWarning &&
             store.state?.storageError == nil)
        issueItem.title = store.state?.storageError == nil ? (zh ? "查看异常" : "Review Issues")
                                                          : (zh ? "检查历史保存" : "Check History Storage")
        switchItem.title = zh ? "切换服务器" : "Switch Server"
        switchItem.isHidden = store.preferences.profiles.count < 2
        if !switchItem.isHidden {
            let choices = NSMenu()
            for profile in store.preferences.profiles {
                let item = choices.addItem(withTitle: profile.title, action: #selector(switchServer(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = profile.id
                item.state = store.profile?.id == profile.id ? .on : .off
            }
            switchItem.submenu = choices
        }
        quitItem.title = zh ? "退出 Lab Monitor" : "Quit Lab Monitor"
        if let snap = store.snapshot {
            readings.view = MenuReadingsView(snap, zh: zh, demo: store.state?.demo == true,
                                            profile: store.profile?.title, stale: store.liveStatus != .online)
        } else {
            let field = NSTextField(labelWithString: "  " + (statusItem.button?.toolTip ?? "—"))
            field.textColor = store.liveStatus == .offline || store.liveStatus == .stale ? .systemRed : .secondaryLabelColor
            field.frame = NSRect(x: 0, y: 0, width: 238, height: 24)
            readings.view = field
        }
    }

    @objc private func settingsAction() { settings(servers: false) }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settingsWindow { store.cancelTest() }
        else { store.dashboardVisible = false }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if notification.object as? NSWindow !== settingsWindow { store.dashboardVisible = false }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if notification.object as? NSWindow !== settingsWindow { store.dashboardVisible = true }
    }

    private func settings(servers: Bool) {
        if let settingsWindow, settingsWindow.isVisible || settingsWindow.isMiniaturized {
            if servers { store.showServers = UUID() }
            if settingsWindow.isMiniaturized { settingsWindow.deminiaturize(nil) }
            settingsWindow.makeKeyAndOrderFront(nil)
        } else {
            let hosting = NSHostingController(rootView: SettingsView(store: store, servers: servers))
            let panel = NSWindow(contentViewController: hosting)
            panel.styleMask = [.titled, .closable, .miniaturizable]
            panel.collectionBehavior.insert(.fullScreenAuxiliary)
            panel.delegate = self
            panel.isReleasedWhenClosed = false
            panel.title = store.zh ? "设置" : "Settings"
            // Resolve SwiftUI's size before positioning the entire titled window.
            panel.setContentSize(hosting.view.fittingSize)
            let dashboard = window.isVisible && !window.isMiniaturized && window.isOnActiveSpace ? window : nil
            if let bounds = (dashboard?.screen ?? NSScreen.main)?.visibleFrame {
                let anchor = dashboard?.frame ?? bounds
                let size = panel.frame.size
                let x = (anchor.midX - size.width / 2).rounded()
                let y = (anchor.midY - size.height / 2).rounded()
                panel.setFrameOrigin(NSPoint(
                    x: max(bounds.minX, min(x, bounds.maxX - size.width)),
                    y: min(bounds.maxY - size.height, max(y, bounds.minY))
                ))
            }
            settingsWindow = panel
            panel.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async { [weak panel] in
                guard let panel, panel.isKeyWindow, !(panel.firstResponder is NSTextView) else { return }
                panel.makeFirstResponder(nil)
            }
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private func applyPreferences() {
        let prefs = store.preferences
        if completions?.profileID != store.profile?.id || !prefs.notify || !prefs.events.contains("completed") {
            flushCompletions()
        }
        NSApp.appearance = prefs.appearance == "system" ? nil :
            NSAppearance(named: prefs.appearance == "dark" ? .darkAqua : .aqua)
        setupMainMenu()
        settingsWindow?.title = store.zh ? "设置" : "Settings"
        // Keep a way to open the dashboard until the user brings it forward.
        if statusItem.isVisible != (menuOnly || prefs.menu) { statusItem.isVisible = menuOnly || prefs.menu }
        updateStatusTip(store.state)
        if prefs.notify && !demoMode {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            if !menuOnly { center.requestAuthorization(options: [.alert]) { _, _ in } }
        }
    }

    private func notify(_ message: WorkerMessage) {
        let prefs = store.preferences
        guard let event = message.event, let profile = store.profile, !demoMode,
              prefs.notify, prefs.events.contains(event == "interrupted" ? "failed" : event) else { return }
        let id = profile.id.uuidString + (message.key ?? event)
        let now = Date()
        lastNotice = lastNotice.filter { now.timeIntervalSince($0.value) < Double(prefs.cooldown) }
        guard lastNotice[id] == nil else { return }
        lastNotice[id] = now
        let count = message.runs?.count ?? 0
        let detail = count > 1 ? (store.zh ? "\(count) 个工作流" : "\(count) workflows") : (message.detail ?? "")
        if event == "completed" {
            if completions?.append(profile: profile.id, now: now, outcome: message.outcome) == true { return }
            flushCompletions()
            let batch = CompletionBatch(profile: profile, detail: detail, now: now, outcome: message.outcome)
            completions = batch
            let delay = batch.deadline.timeIntervalSince(now)
            completionTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.flushCompletions()
            }
            return
        }
        let label = eventTitle(event, store.zh)
        postNotice(profile.title, detail.isEmpty ? label : "\(label) · \(detail)" + (event == "disk" ? " GiB" : ""),
                   route: NoticeRoute(profile: profile.id, event: event, runs: message.runs ?? [],
                                      outcomes: message.outcome.map { [$0] } ?? []))
    }

    private func flushCompletions() {
        completionTimer?.cancel()
        completionTimer = nil
        guard let batch = completions else { return }
        completions = nil
        if store.preferences.notify && store.preferences.events.contains("completed") {
            postNotice(batch.title, batch.body(store.zh), route:
                       NoticeRoute(profile: batch.profileID, event: "completed", outcomes: batch.outcomes))
        }
    }

    private func postNotice(_ title: String, _ body: String, route: NoticeRoute) {
        let content = UNMutableNotificationContent()
        content.title = "Lab Monitor · \(title)"
        content.body = body
        if let data = try? JSONEncoder().encode(route) { content.userInfo = ["destination": data] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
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
        let data = response.notification.request.content.userInfo["destination"] as? Data
        Task { @MainActor in
            self.showWindow()
            if let data, let route = try? JSONDecoder().decode(NoticeRoute.self, from: data) {
                if route.profile != self.store.profile?.id {
                    let alert = NSAlert()
                    let title = self.store.preferences.profiles.first { $0.id == route.profile }?.title ?? "—"
                    alert.messageText = self.store.zh ? "来自其他服务器的通知" : "Notification from another server"
                    alert.informativeText = title + (self.store.zh ? " · 当前监控未切换。" : " · Monitoring has not switched.")
                    alert.runModal()
                } else { self.store.navigate(route) }
            }
            complete()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let focusMonitor { NSEvent.removeMonitor(focusMonitor) }
        recovery?.cancel()
        pathMonitor.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        flushCompletions()
        store.stop()
        WorkerDiagnostics.flush()
    }
}

// MARK: - Entrypoint

@main
enum LabMonitorNativeApp {
    @MainActor
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = DesktopAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
