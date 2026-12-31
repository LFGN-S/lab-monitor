import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

func eventTitle(_ event: String, _ zh: Bool) -> String {
    switch event {
    case "completed": return zh ? "工作流完成" : "Workflow completed"
    case "failed": return zh ? "工作流失败" : "Workflow failed"
    case "interrupted": return zh ? "工作流中断" : "Workflow interrupted"
    case "ruleError": return zh ? "首次报错，工作流仍在运行" : "First error while running"
    case "offline": return zh ? "连接中断" : "Connection lost"
    case "online": return zh ? "连接恢复" : "Connection restored"
    default: return zh ? "磁盘剩余空间不足" : "Low disk space"
    }
}

struct SettingsView: View {
    @Bindable var store: MonitorStore
    @State private var tab: Int
    @State private var draft: ServerProfile
    @State private var privateKey: Bool
    @State private var timing: Monitoring
    @State private var aliases: [String] = []
    @State private var customThreshold: String
    @State private var useCustomThreshold: Bool
    @State private var loginStatus: SMAppService.Status = .notRegistered
    @State private var loginError: String?
    @State private var showArchive = false
    private var zh: Bool { store.zh }
    private var saved: ServerProfile? { store.preferences.profiles.first { $0.id == draft.id } }
    private var newScope: Bool { saved.map { $0.scope != draft.scope } ?? false }

    init(store: MonitorStore, servers: Bool) {
        self.store = store
        let profile = store.profile ?? store.preferences.profiles.first ?? ServerProfile()
        _draft = State(initialValue: profile)
        _privateKey = State(initialValue: !profile.key.isEmpty)
        _tab = State(initialValue: servers || store.profile == nil ? 1 : 0)
        _timing = State(initialValue: store.preferences.monitoring)
        _customThreshold = State(initialValue: String(profile.threshold > 0 ? profile.threshold : 500))
        _useCustomThreshold = State(initialValue: profile.threshold > 0)
    }

    private func preference<T>(_ key: WritableKeyPath<Preferences,T>) -> Binding<T> {
        Binding(get: { store.preferences[keyPath: key] }, set: { value in
            var next = store.preferences
            next[keyPath: key] = value
            store.save(next)
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            MonitorPicker(selection: $tab, options: [(0, zh ? "通用" : "General"),
                (1, zh ? "服务器" : "Servers"), (2, zh ? "监控" : "Monitoring")])
                .padding(.vertical, 12)
            Divider()
            if tab == 1 {
                HStack(spacing: 0) {
                    profileList
                    Divider()
                    serverEditor
                }
            } else {
                StableScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if tab == 0 { general } else { monitoring }
                    }.padding(.vertical, 24)
                }
            }
        }
        .frame(width: 760, height: 596)
        .background(LFGN.paper)
        .tint(LFGN.series)
        .onChange(of: draft) { store.cancelTest() }
        .onChange(of: tab) { store.cancelTest() }
        .onDisappear { store.cancelTest() }
        .onChange(of: store.showServers) { tab = 1 }
        .onChange(of: store.preferences.profiles) {
            if let saved {
                draft.archive = saved.archive
            }
        }
        .sheet(isPresented: $showArchive) { ArchivePanel(store: store) }
        .task(id: tab) {
            guard tab == 1, !store.demoMode else { return }
            // Discover only explicit aliases. OpenSSH evaluates the user's configuration.
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
            aliases = ServerProfile.aliases(in: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let rows = content()
        return VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 18, design: .serif))
            NativeCard(padding: 14) {
                VStack(spacing: 10) { rows }
            }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: tab == 1 ? 125 : 185, alignment: .leading)
            Spacer(minLength: 0)
            control().labelsHidden()
        }.frame(minHeight: 26)
    }

    @ViewBuilder private var general: some View {
        group(zh ? "界面" : "Interface") {
            row(zh ? "语言" : "Language") {
                MonitorPicker(selection: preference(\.language), options: [
                    ("system", zh ? "跟随系统" : "System"), ("en","English"), ("zh","简体中文")])
            }
            Divider()
            row(zh ? "外观" : "Appearance") {
                MonitorPicker(selection: preference(\.appearance), options: [
                    ("system", zh ? "跟随系统" : "System"), ("light", zh ? "浅色" : "Light"), ("dark", zh ? "深色" : "Dark")])
            }
            Divider()
            row(zh ? "显示大小" : "Interface size") {
                MonitorPicker(selection: $store.zoomStep, options: (-1...3).map { ($0, "\(100 + 10 * $0)%") })
            }
        }
        group(zh ? "启动与菜单栏" : "Startup & Menu Bar") {
            row(zh ? "启动页面" : "Default page") {
                Picker(zh ? "启动页面" : "Default page", selection: preference(\.landing)) {
                    Text(zh ? "上次打开的页面" : "Last opened").tag("last")
                    ForEach(SidebarSection.allCases) { Text($0.title(zh: zh)).tag($0.rawValue) }
                }.frame(width: 160).modifier(ClickPointer())
            }
            Divider()
            row(zh ? "登录时自动启动" : "Launch at login") {
                if loginStatus == .requiresApproval {
                    Button(zh ? "前往系统设置批准…" : "Approve in System Settings…") {
                        SMAppService.openSystemSettingsLoginItems()
                    }.modifier(ClickPointer())
                }
                Toggle(zh ? "登录时自动启动" : "Launch at login", isOn: Binding(
                    get: { loginStatus == .enabled },
                    set: setLaunchAtLogin
                ))
                .toggleStyle(.switch).modifier(ClickPointer())
                .disabled(store.demoMode)
            }
            .onAppear(perform: refreshLoginStatus)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshLoginStatus()
            }
            .alert(zh ? "无法更改登录项" : "Couldn’t change login item", isPresented: Binding(
                get: { loginError != nil }, set: { if !$0 { loginError = nil } }
            )) {
                Button(zh ? "打开系统设置…" : "Open System Settings…") {
                    SMAppService.openSystemSettingsLoginItems()
                }
                Button(zh ? "好" : "OK", role: .cancel) {}
            } message: {
                Text(loginError ?? "")
            }
            Divider()
            row(zh ? "在菜单栏中显示" : "Show in menu bar") {
                Toggle(zh ? "在菜单栏中显示" : "Show in menu bar", isOn: preference(\.menu)).toggleStyle(.switch).modifier(ClickPointer())
            }
            Divider()
            row(zh ? "菜单栏显示 CPU 占用" : "Include CPU usage") {
                Toggle("CPU", isOn: Binding(get: { store.preferences.compactMenu }, set: { value in
                    var next = store.preferences
                    next.compactMenu = value
                    store.save(next)
                })).toggleStyle(.switch).modifier(ClickPointer()).disabled(!store.preferences.menu)
            }
        }
    }

    private func refreshLoginStatus() {
        guard !store.demoMode else { return }
        loginStatus = SMAppService.mainApp.status
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !store.demoMode else { return }
        let service = SMAppService.mainApp
        defer { refreshLoginStatus() }
        do {
            if enabled {
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else if service.status != .enabled {
                    try service.register()
                }
            } else if service.status == .enabled {
                try service.unregister()
            }
        } catch {
            if service.status != .requiresApproval { loginError = error.localizedDescription }
        }
    }

    @ViewBuilder private var monitoring: some View {
        group(zh ? "采样" : "Sampling") {
            row(zh ? "资源采样" : "Resource sampling") {
                MonitorPicker(selection: $timing.interval, options: [(15,"15s"),(30,"30s"),(60,"1m"),(120,"2m"),(300,"5m")])
            }
            row(zh ? "个人目录扫描" : "Storage scan") {
                MonitorPicker(selection: $timing.scan, options: [(0,zh ? "手动" : "Manual"),(3600,"1h"),(7200,"2h"),
                    (21600,"6h"),(43200,"12h"),(86400,"24h")])
            }
        }
        .overlay(alignment: .topTrailing) {
            Button(zh ? "应用" : "Apply") {
                var next = store.preferences
                next.monitoring = timing
                store.save(next)
            }
            .controlSize(.small).buttonStyle(.borderedProminent)
            .modifier(ClickPointer())
            .disabled(timing == store.preferences.monitoring)
        }
        group(zh ? "历史记录" : "History") {
            HStack(spacing: 12) {
                if let profile = store.profile {
                    Text(profile.title).lineLimit(1)
                    Spacer()
                    Text(profile.archive.summary(zh))
                        .foregroundStyle(LFGN.secondary).lineLimit(1)
                } else {
                    Text(zh ? "未选择服务器" : "No server selected").foregroundStyle(LFGN.label)
                    Spacer()
                }
                Button(zh ? "管理历史…" : "Manage History…") { showArchive = true }
                    .modifier(ClickPointer()).disabled(store.demoMode || store.preferences.profiles.isEmpty)
            }
        }
        group(zh ? "通知" : "Notifications") {
            row(zh ? "macOS 通知" : "macOS notifications") {
                Toggle(zh ? "macOS 通知" : "macOS notifications", isOn: preference(\.notify)).toggleStyle(.switch).modifier(ClickPointer())
            }
            Divider()
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 12) {
                ForEach(["completed","failed","offline","online","disk","ruleError"], id: \.self) { event in
                    Toggle(eventTitle(event, zh), isOn: Binding(get: { store.preferences.events.contains(event) },
                        set: { enabled in
                            var next = store.preferences
                            if enabled { next.events.insert(event) } else { next.events.remove(event) }
                            store.save(next)
                        })).modifier(ClickPointer())
                }
            }.disabled(!store.preferences.notify)
            row(zh ? "重复通知间隔" : "Repeat cooldown") {
                MonitorPicker(selection: preference(\.cooldown), options: [(0,zh ? "无" : "None"), (300,"5m"), (600,"10m"), (1800,"30m")])
            }.disabled(!store.preferences.notify)
        }
    }

    private func edit(_ profile: ServerProfile) {
        store.cancelTest()
        draft = profile
        privateKey = !profile.key.isEmpty
        useCustomThreshold = profile.threshold > 0
        customThreshold = String(profile.threshold > 0 ? profile.threshold : 500)
    }

    private var profileList: some View {
        VStack(spacing: 8) {
            StableScrollView(inset: 22) {
                VStack(spacing: 4) {
                    ForEach(store.preferences.profiles) { server in
                        Button { edit(server) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(server.title).fontWeight(.medium)
                                    if server.title != server.host {
                                        Text(server.host).foregroundStyle(LFGN.label).font(.system(size: 12))
                                    }
                                }.lineLimit(1)
                                Spacer()
                                if server.id == store.profile?.id {
                                    Image(systemName: "checkmark").foregroundStyle(LFGN.series)
                                }
                            }.padding(10).frame(minHeight: 41)
                                .background(draft.id == server.id ? LFGN.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }.buttonStyle(InteractiveStyle())
                    }
                }
            }
            Divider().padding(.horizontal, 16)
            HStack {
                Button { edit(ServerProfile()) } label: { Image(systemName: "plus") }
                    .modifier(ClickPointer()).help(zh ? "添加服务器" : "Add Server")
                Button { remove() } label: { Image(systemName: "minus") }
                    .modifier(ClickPointer()).disabled(saved == nil)
                    .help(zh ? "移除配置" : "Remove profile")
                Spacer()
            }.padding(.horizontal, 20).padding(.vertical, 4).disabled(store.demoMode)
        }.padding(.vertical, 10).frame(width: 196).background(LFGN.sidebar)
    }

    private func remove() {
        guard let saved else { return }
        let alert = NSAlert()
        alert.messageText = zh ? "移除“\(saved.title)”？" : "Remove “\(saved.title)”?"
        let active = saved.id == store.profile?.id
        let warning = active ? (zh ? "监控和通知将暂停，远程任务继续运行。\n" : "Monitoring and alerts will stop. Remote jobs keep running.\n") : ""
        alert.informativeText = warning + (zh ? "保留的历史仅存于本机，不会自动关联新配置。" : "Kept history stays on this Mac and will not be linked to new profiles.")
        alert.addButton(withTitle: zh ? "移除并保留历史" : "Remove and Keep History")
        alert.addButton(withTitle: zh ? "取消" : "Cancel")
        alert.addButton(withTitle: zh ? "移除并删除历史" : "Remove and Delete History").hasDestructiveAction = true
        let result = alert.runModal()
        guard result == .alertFirstButtonReturn || result == .alertThirdButtonReturn else { return }
        if store.remove(saved.id, deleteHistory: result == .alertThirdButtonReturn) {
            edit(store.profile ?? store.preferences.profiles.first ?? ServerProfile())
        }
    }

    private func persist(asNew: Bool = false) {
        var next = store.preferences
        let item = next.saveProfile(draft, asNew: asNew)
        if store.save(next) { edit(item) }
    }

    private var response: MonitorState? {
        store.testState ?? (draft.id == store.profile?.id && draft.key == store.profile?.key && !newScope ? store.state : nil)
    }
    private var conflict: Bool { response?.errorKind == "identity" && saved != nil && !newScope }
    private var validThreshold: Bool { !useCustomThreshold || (Int(customThreshold) ?? 0) > 0 }
    private var ready: Bool { draft.valid && validThreshold && (!privateKey || !draft.key.isEmpty) && !store.demoMode }
    private var serverEditor: some View {
        VStack(spacing: 0) {
            StableScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    connection
                    group(zh ? "监控范围" : "Monitoring scope") {
                        row(zh ? "监控用户" : "Monitor user") { TextField(zh ? "登录用户" : "Login user", text: $draft.user) }
                        row(zh ? "主目录" : "Home directory") { TextField(zh ? "自动" : "Automatic", text: $draft.home) }
                        row(zh ? "磁盘路径" : "Storage path") { TextField(zh ? "主目录所在磁盘" : "Home volume", text: $draft.mount) }
                        row(zh ? "低空间提醒" : "Low disk alert") {
                            if useCustomThreshold {
                                TextField("", text: Binding(get: { customThreshold }, set: { text in
                                    customThreshold = text
                                    draft.threshold = Int(text) ?? -1
                                }))
                                    .frame(width: 76).multilineTextAlignment(.trailing)
                                    .accessibilityLabel(zh ? "剩余空间阈值" : "Free space threshold")
                                Text("GiB").foregroundStyle(LFGN.label)
                            }
                            Picker("", selection: Binding(get: { useCustomThreshold }, set: { custom in
                                useCustomThreshold = custom
                                draft.threshold = custom ? (Int(customThreshold) ?? -1) : 0
                            })) {
                                Text(zh ? "自动" : "Automatic").tag(false)
                                Text(zh ? "自定义" : "Custom").tag(true)
                            }.frame(width: 132).modifier(ClickPointer())
                        }
                        if !validThreshold {
                            Text(zh ? "请输入大于 0 的整数（GiB）。" : "Enter a whole number of GiB greater than zero.")
                                .foregroundStyle(LFGN.danger).font(.system(size: 12))
                        }
                    }
                    if let snap = store.testState?.snapshot ?? (draft == store.profile ? store.snapshot : nil) {
                        information(snap)
                    }
                }.padding(.vertical, 18)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                result
                HStack {
                    Button(zh ? "测试连接" : "Test Connection") { store.test(draft) }
                        .modifier(ClickPointer()).disabled(!ready || store.testing)
                    if store.testing { ProgressView().controlSize(.small) }
                    Spacer()
                    if saved != nil && draft == saved && draft.id != store.profile?.id && !conflict {
                        Button(zh ? "切换到此服务器" : "Use Server") { store.select(draft.id) }.modifier(ClickPointer())
                    }
                    if conflict {
                        Button(zh ? "另存为新服务器" : "Save as New Server") { persist(asNew: true) }
                            .buttonStyle(.borderedProminent).modifier(ClickPointer()).disabled(!ready || store.testing)
                    } else {
                        Button(newScope ? (zh ? "另存为新服务器" : "Save as New Server") : (zh ? "保存" : "Save")) {
                            persist()
                        }.buttonStyle(.borderedProminent).modifier(ClickPointer()).disabled(!ready || store.testing || saved == draft)
                    }
                }
            }.padding(.vertical, 16).padding(.horizontal, LFGN.contentInset).background(LFGN.surface)
        }
    }

    private var connection: some View {
        group(zh ? "连接" : "Connection") {
            row(zh ? "名称" : "Name") { TextField(zh ? "可选" : "Optional", text: $draft.name) }
            row(zh ? "SSH 主机" : "SSH host") {
                TextField(zh ? "主机名或别名" : "Hostname or alias", text: $draft.host)
                if !aliases.isEmpty {
                    Menu("SSH Config") {
                        ForEach(aliases, id: \.self) { host in Button(host) { draft.host = host } }
                    }.fixedSize().modifier(ClickPointer())
                }
            }
            row(zh ? "登录用户" : "Login user") {
                TextField(zh ? "自动" : "Automatic", text: $draft.login)
                Text(zh ? "端口" : "Port")
                TextField(zh ? "自动" : "Auto", text: $draft.port).accessibilityLabel(zh ? "端口" : "Port").frame(width: 74)
            }
            row(zh ? "认证方式" : "Authentication") {
                MonitorPicker(selection: $privateKey, options: [(false,"System SSH"), (true,zh ? "私钥" : "Private Key")])
                    .onChange(of: privateKey) { store.cancelTest(); if !privateKey { draft.key = "" } }
            }
            if privateKey {
                row(zh ? "私钥文件" : "Key file") {
                    Text(draft.key).lineLimit(1).truncationMode(.middle)
                    Button(zh ? "选择…" : "Choose…") {
                        let panel = NSOpenPanel()
                        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
                        panel.showsHiddenFiles = true
                        if panel.runModal() == .OK, let url = panel.url { draft.key = url.path }
                    }.modifier(ClickPointer())
                }
            }
        }
    }

    private func information(_ snap: Snapshot) -> some View {
        group(zh ? "服务器信息" : "Server information") {
            row(zh ? "系统" : "System") { Text(snap.os ?? snap.hostname) }
            row("CPU") { Text("\(snap.cpu.totalCores) · \(snap.cpuName ?? "")").lineLimit(1) }
            row(zh ? "内存" : "Memory") { Text(Fmt.gib(snap.memory.totalGb)) }
            if let issue = gpuIssue(snap.gpuStatus, zh) {
                row("GPU") { Text(issue).foregroundStyle(LFGN.danger) }
            } else if let cards = snap.gpus, !cards.isEmpty {
                row("GPU") { Text(cards.map(\.shortName).joined(separator: ", ")).lineLimit(2) }
            }
            row(zh ? "主目录" : "Home") { Text(snap.home ?? "—") }
            row(zh ? "存储" : "Storage") {
                Text(snap.disk.available == false ? snap.disk.unavailable(zh) : "\(snap.disk.mount) · \(Fmt.gib(snap.disk.totalGb))")
            }
            if let threshold = snap.disk.threshold, threshold > 0 {
                row(zh ? "提醒阈值" : "Alert threshold") { Text("\(Fmt.cores(threshold)) GiB") }
            }
            if let tools = snap.tools { row(zh ? "可用工具" : "Tools") { Text(tools) } }
        }
    }

    @ViewBuilder private var result: some View {
        if let error = store.testError ?? response?.issue(zh) ?? (draft == store.profile ? store.connectionError : nil) {
            Text(error).foregroundStyle(LFGN.danger).lineLimit(3).textSelection(.enabled)
            if let cmd = draft.terminalCommand(for: response?.errorKind), store.testError == nil {
                Button(zh ? "复制终端命令" : "Copy Terminal Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cmd, forType: .string)
                }.modifier(ClickPointer())
            }
        } else if let snap = store.testState?.snapshot {
            Label("\(snap.user)@\(snap.hostname) · \(snap.cpu.totalCores) CPU · \(Fmt.gib(snap.memory.totalGb))",
                  systemImage: "checkmark.circle").foregroundStyle(LFGN.online)
        } else if newScope {
            Text(zh ? "保留原配置和历史，保存后可手动切换。" : "The original profile and history stay intact. Switch when ready.")
                .foregroundStyle(LFGN.secondary)
        } else if !draft.host.isEmpty && !ready && validThreshold && !store.demoMode {
            Text(zh ? "请检查主机、端口、账号和绝对路径。" : "Check host, port, login and absolute paths.").foregroundStyle(LFGN.danger)
        }
    }
}

// MARK: - Per-server history. All operations here are local, including for inactive profiles.

private extension ArchivePolicy {
    func summary(_ zh: Bool) -> String {
        switch mode {
        case .original: return zh ? "永久保留原始数据" : "Keep all samples forever"
        case .compact5, .compact15:
            let minutes = mode == .compact5 ? 5 : 15
            return zh ? "\(days) 天原始数据 · \(minutes) 分钟汇总" : "\(days)d raw · \(minutes) min summaries"
        case .rolling: return zh ? "仅保留 \(days) 天" : "Keep \(days)d only"
        }
    }
}

@MainActor @Observable
final class ArchiveClient {
    private var worker: Worker?
    var info: ArchiveInfo?
    var error: String?
    var note: String?
    var busy: Bool { worker != nil }

    func perform(_ op: ArchiveOperation, profile: ServerProfile, store: MonitorStore) {
        guard !busy, !store.demoMode else { return }
        error = nil
        note = nil
        if op.kind == "info" { info = nil }
        let job = Worker()
        worker = job
        let start = StartWorker(mode: "archive", profile: profile, settings: store.preferences.monitoring,
                                operation: op)
        do {
            try job.launch(start, in: store.folder) { [weak self, weak job] event in
                guard let self, let job, self.worker === job else { return }
                let zh = store.zh
                switch event {
                case .message(let message):
                    if let info = message.archive {
                        self.info = info
                        if op.kind == "purge" {
                            store.historyWasPruned(profile.id)
                            self.note = zh ? "已清理所选日期之前的记录" : "Earlier records deleted"
                        }
                        if op.kind == "reclaim" { self.note = zh ? "已整理历史数据库" : "Database compacted" }
                        if let rows = message.exported {
                            self.note = zh ? "已导出 \(rows) 行" : "Exported \(rows) rows"
                        }
                    } else {
                        self.error = message.fatal ?? (zh ? "无法读取归档" : "Unable to read history")
                    }
                case .decodeError: return
                case .eof:
                    self.error = zh ? "归档操作中断" : "Archive operation interrupted"
                }
                job.close()
                self.worker = nil
            }
        } catch {
            worker = nil
            self.error = error.localizedDescription
        }
    }
}

struct ArchivePanel: View {
    let store: MonitorStore
    @Environment(\.dismiss) private var dismiss
    @State private var client = ArchiveClient()
    @State private var profileID: UUID
    @State private var draft = ArchivePolicy.Draft()
    private var policy: ArchivePolicy { draft.policy(from: saved) }
    @State private var dataset = "resources"
    @State private var dates = CalendarRange(first: Calendar.current.date(byAdding: .day, value: -6, to: Date())!, last: Date())
    @State private var cutoff = Calendar.current.date(byAdding: .day, value: -90, to: Date())!
    private var zh: Bool { store.zh }
    private var profile: ServerProfile? { store.preferences.profiles.first { $0.id == profileID } }
    private var saved: ArchivePolicy { profile?.archive ?? ArchivePolicy() }
    private var cutoffDay: Date { Calendar.current.startOfDay(for: cutoff) }

    init(store: MonitorStore) {
        self.store = store
        _profileID = State(initialValue: store.profile?.id ?? store.preferences.profiles.first?.id ?? UUID())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(zh ? "历史保留" : "History retention").font(.system(size: 21, design: .serif))
                Spacer()
                if store.preferences.profiles.count > 1 {
                    Picker(zh ? "服务器" : "Server", selection: $profileID) {
                        ForEach(store.preferences.profiles) { Text($0.title).tag($0.id) }
                    }.labelsHidden().frame(width: 200).modifier(ClickPointer()).disabled(client.busy || saved != policy)
                } else if let profile {
                    Text(profile.title).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(LFGN.secondary).help(profile.title)
                }
            }
            .padding(.horizontal, LFGN.contentInset)
            if let profile {
                StableScrollView {
                    VStack(spacing: 14) {
                        overview
                        retention
                        if saved == policy { historyActions(profile) }
                    }
                }
                .modifier(InspectorFocus())
                .disabled(client.busy)
            }
            Divider().padding(.horizontal, LFGN.contentInset)
            HStack {
                if saved == policy {
                    if client.busy { ProgressView().controlSize(.small) }
                    if let error = client.error {
                        Text(error).foregroundStyle(LFGN.danger).lineLimit(2).help(error)
                    } else if let note = client.note {
                        Text(note).foregroundStyle(LFGN.online)
                    }
                    Spacer()
                    Button(zh ? "完成" : "Done") { dismiss() }.modifier(ClickPointer()).keyboardShortcut(.cancelAction)
                } else {
                    Button(zh ? "取消" : "Cancel") { dismiss() }.modifier(ClickPointer()).keyboardShortcut(.cancelAction)
                    Spacer()
                    if let profile {
                        Button((zh ? "应用" : "Apply") + (draft.choice == .all ? "" : "…")) {
                            apply(profile)
                        }.buttonStyle(.borderedProminent).modifier(ClickPointer())
                    }
                }
            }.padding(.horizontal, LFGN.contentInset).disabled(client.busy)
        }
        .padding(.vertical, 22).frame(width: 550, height: 518)
        .background(LFGN.paper).tint(LFGN.series)
        .environment(\.locale, Locale(identifier: zh ? "zh_CN" : "en_US"))
        .interactiveDismissDisabled(client.busy)
        .onChange(of: profileID, initial: true) { _, _ in
            draft = ArchivePolicy.Draft(saved)
            if let profile { client.perform(ArchiveOperation(kind: "info"), profile: profile, store: store) }
        }
    }

    private var retention: some View {
        NativeCard(padding: 14) {
            VStack(spacing: 12) {
                MonitorPicker(selection: $draft.choice, options: [
                    (.all, zh ? "全部保留" : "Keep all samples"),
                    (.summarize, zh ? "汇总旧记录" : "Summarize older data"),
                    (.delete, zh ? "到期删除" : "Auto-delete")
                ], expanded: true)
                if draft.choice == .all {
                    Text(zh ? "永久保留原始采样和工作流结果。" : "Keep original readings and workflow results forever.")
                        .foregroundStyle(LFGN.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack {
                        Text(zh ? "保留原始记录" : "Keep full detail for")
                        Spacer()
                        MonitorPicker(selection: $draft.days, options: [1,3,7].map {
                            ($0, zh ? "\($0) 天" : ($0 == 1 ? "1 day" : "\($0) days"))
                        })
                    }
                    if draft.choice == .summarize {
                        HStack {
                            Text(zh ? "旧记录汇总间隔" : "Summarize older samples every")
                            Spacer()
                            MonitorPicker(selection: $draft.minutes, options: [5,15].map {
                                ($0, zh ? "\($0) 分钟" : "\($0) min")
                            })
                        }
                    }
                    Divider()
                    Label {
                        Text(consequence).foregroundStyle(LFGN.secondary).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(draft.choice == .delete ? LFGN.danger : LFGN.series)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var consequence: String {
        let days = draft.days == 1 ? "1 day" : "\(draft.days) days"
        if draft.choice == .delete {
            return zh ? "超过 \(draft.days) 天的采样、汇总和工作流结果将被删除。" :
                "Readings, summaries and workflow results older than \(days) will be deleted."
        }
        return zh ? "超过 \(draft.days) 天的原始采样将替换为 \(draft.minutes) 分钟汇总，工作流结果保留。" :
            "After \(days), \(draft.minutes)-minute summaries replace individual readings. Workflow results are kept."
    }

    @ViewBuilder private func historyActions(_ profile: ServerProfile) -> some View {
        NativeCard(padding: 14) {
            VStack(spacing: 12) {
                HStack {
                    MonitorPicker(selection: $dataset, options: [
                        ("resources", zh ? "资源采样" : "Resources"), ("workflows", zh ? "工作流结果" : "Workflows")
                    ])
                    Spacer()
                    Button(zh ? "导出 CSV…" : "Export CSV…") { export(profile) }
                        .modifier(ClickPointer()).disabled(!dates.valid || client.info?.first == nil)
                }
                CalendarFields(dates: $dates, zh: zh)
            }
        }
        Divider()
        HStack {
            CalendarDayField(label: zh ? "清理此日期之前的数据" : "Delete records before", date: $cutoff)
            Spacer()
            let canDelete = (client.info?.first ?? .infinity) < cutoffDay.timeIntervalSince1970
            Button(role: .destructive) { purge(profile) } label: {
                Label(zh ? "清理…" : "Delete…", systemImage: "trash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(canDelete ? LFGN.danger : LFGN.controlLine)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background((canDelete ? LFGN.danger : LFGN.controlLine).opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(InteractiveStyle()).disabled(!canDelete)
        }
    }

    private var overview: some View {
        NativeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if let start = client.info?.first, let end = client.info?.last {
                        Text(Fmt.archiveDay(Date(timeIntervalSince1970: start))
                             + " – " + Fmt.archiveDay(Date(timeIntervalSince1970: end))).monospacedDigit()
                    } else {
                        Text(client.busy ? (zh ? "读取中…" : "Loading…") : (zh ? "暂无记录" : "No records"))
                    }
                    Spacer()
                    Text(client.info.map {
                        $0.size < 1_048_576 ? "\($0.size/1024) KiB" : Fmt.mib(Double($0.size)/1_048_576)
                    } ?? "—")
                        .fontWeight(.medium)
                }
                HStack {
                    MicroStat(label: zh ? "原始采样" : "Raw samples", value: client.info?.samples.formatted() ?? "—")
                    Spacer()
                    if saved.mode != .original || (client.info?.bins ?? 0) > 0 {
                        MicroStat(label: zh ? "归档区间" : "Summary bins", value: client.info?.bins.formatted() ?? "—")
                        Spacer()
                    }
                    MicroStat(label: zh ? "工作流结果" : "Workflows", value: client.info?.tasks.formatted() ?? "—", alignment: .trailing)
                }
                if let info = client.info, let file = info.fileBytes, let reusable = info.reusable {
                    HStack {
                        let bytes = ByteCountFormatter.string(fromByteCount: Int64(file), countStyle: .binary)
                        let free = ByteCountFormatter.string(fromByteCount: Int64(reusable), countStyle: .binary)
                        Text(zh ? "主文件 \(bytes) · 可复用 \(free)" : "Main file \(bytes) · Reusable \(free)")
                            .font(.system(size: 12)).foregroundStyle(LFGN.label)
                        Spacer()
                        if reusable > 0, let server = profile {
                            Button(zh ? "回收空间…" : "Reclaim Space…") {
                                let title = zh ? "整理本机历史数据库？" : "Compact local history?"
                                let detail = zh ? "保留全部记录。需要临时磁盘空间，写入可能短暂等待。" :
                                    "All records are retained. This needs temporary disk space and may delay writes."
                                if confirm(title, detail, zh ? "回收空间" : "Reclaim Space") {
                                    client.perform(ArchiveOperation(kind:"reclaim"), profile:server, store:store)
                                }
                            }.modifier(ClickPointer())
                        }
                    }
                    if let n = info.conflicts, n > 0 {
                        Text(zh ? "\(n) 条时间重叠的采样已隔离，未计入趋势和导出。" :
                             "\(n) overlapping samples kept separately, excluded from charts and exports.")
                            .font(.system(size: 12)).foregroundStyle(LFGN.warning)
                    }
                    if let n = info.overlaps, n > 0 {
                        Text(zh ? "发现 \(n) 个旧汇总区间重叠，统计可能重复。已保留原记录。" :
                             "\(n) overlapping older summaries. Counts may include duplicates. Originals retained.")
                            .font(.system(size: 12)).foregroundStyle(LFGN.warning)
                    }
                }
            }
        }
    }

    private func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: zh ? "取消" : "Cancel")
        alert.addButton(withTitle: action).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func apply(_ server: ServerProfile) {
        guard let index = store.preferences.profiles.firstIndex(where: { $0.id == server.id }) else { return }
        if policy.mode != .original {
            let detail = consequence + (zh ? " 下次成功采样时生效，无法撤销。" :
                " This takes effect on the next successful sample and cannot be undone.")
            guard confirm(zh ? "更改 \(server.title) 的保存策略？" : "Change retention for \(server.title)?",
                          detail, zh ? "确认更改" : "Change Retention") else { return }
        }
        var next = store.preferences
        next.profiles[index].archive = policy
        if store.save(next) { client.note = zh ? "已更新保存策略" : "Retention updated" }
    }

    private func export(_ server: ServerProfile) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Lab-Monitor-\(dataset).csv"
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        client.perform(ArchiveOperation(kind: "export", dataset: dataset, start: dates.start.timeIntervalSince1970,
                                        end: dates.end.timeIntervalSince1970, path: path), profile: server, store: store)
    }

    private func purge(_ server: ServerProfile) {
        let date = Fmt.archiveDay(cutoffDay)
        guard confirm(zh ? "清理 \(server.title) 的历史？" : "Delete history for \(server.title)?",
                      zh ? "永久删除 \(date) 之前的资源采样、归档和工作流结果。此操作不可撤销。"
                         : "Permanently delete samples, archives and workflow results before \(date). This cannot be undone.",
                      zh ? "永久删除" : "Delete Permanently") else { return }
        client.perform(ArchiveOperation(kind: "purge", end: cutoffDay.timeIntervalSince1970), profile: server, store: store)
    }
}
