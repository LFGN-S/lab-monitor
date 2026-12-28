import AppKit
import Observation

// Each selection owns a pair of inherited pipes. There is no network listener.
struct StartWorker: Encodable {
    let mode: String
    let profile: ServerProfile?
    let settings: Monitoring
    let source: String
    var operation: ArchiveOperation?
}

// Only these codes can reach disk. Raw stderr, paths, profile identifiers,
// exception messages and process arguments never enter the writer.
struct WorkerDiagnostics {
    enum Code: String {
        case timeout, dns, refused, network, auth, key, keyPermissions, changed, unknownHost, identity, configuration
        case sampleFailed, recovered, database, scanFailed, scanTimeout, historyFailed
        case invalidMessage, workerFault, unexpectedExit, launchFailed
    }
    private static let queue = DispatchQueue(label: "monitor.diagnostics", qos: .utility)
    private let directory: URL
    private var failed = false
    private var lastDay = -1

    init(folder: URL) { directory = folder.appendingPathComponent("Diagnostics", isDirectory: true) }

    static func flush() { queue.sync {} }

    mutating func observe(_ msg: WorkerMessage) {
        var code = msg.diagnostic.flatMap(Code.init)
        if msg.sampled == true, let state = msg.state {
            if !state.ok {
                code = state.errorKind.flatMap(Code.init) ?? .sampleFailed
            } else if failed {
                code = .recovered
            }
            failed = !state.ok
        } else if code == nil {
            if msg.fatal != nil { code = .workerFault }
            else if msg.scanned == true && msg.state?.diskError != nil { code = .scanFailed }
            else if msg.historyError != nil { code = .historyFailed }
        }
        record(code)
    }

    mutating func record(_ code: Code?, now: Date = Date()) {
        let day = Int(now.timeIntervalSince1970 / 86400)
        let rotate = day != lastDay
        guard rotate || code != nil else { return }
        lastDay = day
        Self.queue.async { [directory] in
            try? Self.write(code, to: directory, now: now, rotate: rotate)
        }
    }

    // Seven UTC days, at most 256 KiB each. Logging failures never interrupt a sample.
    static func write(_ code: Code?, to directory: URL, now: Date, rotate: Bool) throws {
        let fm = FileManager.default
        let stamp = now.ISO8601Format()
        let today = stamp.prefix(10)
        if (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return }
        if rotate {
            let first = now.addingTimeInterval(-6 * 86400).ISO8601Format().prefix(10)
            for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
                let name = url.lastPathComponent
                guard name.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}\.log$"#, options: .regularExpression) != nil else { continue }
                if name.prefix(10) < first { unlink(url.path) }
            }
        }
        guard let code else { return }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("\(today).log")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let line = Data("\(stamp) \(code.rawValue)\n".utf8)
        if try file.seekToEnd() + UInt64(line.count) > 256 * 1024 { try file.truncate(atOffset: 0) }
        try file.write(contentsOf: line)
    }
}

@MainActor
final class Worker {
    enum Event { case message(WorkerMessage), decodeError, eof(Int32) }
    private static var running: [ObjectIdentifier: Worker] = [:]
    private var profileID: UUID?
    private var closing = false
    private var diagnostics: WorkerDiagnostics?
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    func launch(_ start: StartWorker, in folder: URL, receive: @escaping @MainActor (Event) -> Void) throws {
        profileID = start.profile?.id
        if start.mode != "demo" {
            diagnostics = WorkerDiagnostics(folder: folder)
            diagnostics?.record(nil)
        }
        process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("monitor-service")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = folder
        do { try process.run() }
        catch { diagnostics?.record(.launchFailed); throw error }
        Self.running[ObjectIdentifier(self)] = self
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [self, process] in
            var pending = Data()
            let decoder = JSONDecoder()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 10) {
                    let event: Event
                    do { event = .message(try decoder.decode(WorkerMessage.self, from: pending.prefix(upTo: end))) }
                    catch { event = .decodeError }
                    pending.removeSubrange(...end)
                    DispatchQueue.main.async {
                        guard !self.closing else { return }
                        switch event {
                        case .message(let msg): self.diagnostics?.observe(msg)
                        case .decodeError: self.diagnostics?.record(.invalidMessage)
                        case .eof: break
                        }
                        receive(event)
                    }
                }
            }
            let truncated = !pending.isEmpty
            DispatchQueue.main.async {
                if !self.closing {
                    if truncated { self.diagnostics?.record(.invalidMessage); receive(.decodeError) }
                    if start.mode == "run" { self.diagnostics?.record(.unexpectedExit) }
                }
                self.close()
            }
            process.waitUntilExit()
            DispatchQueue.main.async {
                Self.running[ObjectIdentifier(self)] = nil
                receive(.eof(process.terminationStatus))
            }
        }
        do { try send(start) }
        catch { close(); throw error }
    }

    func send<T: Encodable>(_ value: T) throws {
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(value) + Data([10]))
    }

    func close() {
        guard !closing else { return }
        closing = true
        try? input.fileHandleForWriting.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    // Also include workers retired by a recent profile change or test cancellation.
    static func drain(profileID: UUID? = nil) -> Bool {
        let pending = running.values.filter { profileID == nil || $0.profileID == profileID }
        for worker in pending { worker.close() }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        while pending.contains(where: { $0.process.isRunning }) {
            if ProcessInfo.processInfo.systemUptime >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }
}

@MainActor
@Observable
final class MonitorStore {
    let demoMode: Bool
    let folder: URL
    let source: String
    private var worker: Worker?
    private var tester: Worker?
    private var clockTask: Task<Void, Never>?
    var preferences = Preferences()
    var profile: ServerProfile? { preferences.active }
    var state: MonitorState?
    var session = UUID()
    var zoomStep = min(3, max(-1, UserDefaults.standard.integer(forKey: "lm.zoom"))) {
        didSet { if !demoMode { UserDefaults.standard.set(zoomStep, forKey: "lm.zoom") } }
    }
    private struct CachedPlot {
        let data: HistoryResponse
        let sampledAt: Double?
        let pixels: Int
    }
    @ObservationIgnored private var plots: [TrendWindow: CachedPlot] = [:]
    @ObservationIgnored private var requestID: UUID?
    @ObservationIgnored private var pixels = 480
    private(set) var plot: HistoryResponse?
    private(set) var loadingHistory = false
    private(set) var workflowPage: WorkflowPage?
    private(set) var taskFilter = "all"
    private var taskPageIndex = 0
    @ObservationIgnored var dashboardVisible = true {
        didSet { if dashboardVisible != oldValue { requestRange() } }
    }
    var sparklineHistory: [HistoryPoint] = []
    private(set) var workflowTarget: WorkflowInfo.ID?
    var selectedSection: SidebarSection = .overview {
        didSet {
            guard oldValue != selectedSection else { return }
            if selectedSection != .workflows { workflowTarget = nil }
            if !demoMode { UserDefaults.standard.set(selectedSection.rawValue, forKey: "lm.section") }
            requestRange()
        }
    }
    var trendWindow: TrendWindow = .preset(.hours24) {
        didSet {
            guard oldValue != trendWindow else { return }
            if case .dates = oldValue { plots[oldValue] = nil }
            if case .preset(let range) = trendWindow, !demoMode {
                UserDefaults.standard.set(range.rawValue, forKey: "lm.range")
            }
            requestRange()
        }
    }
    var zh: Bool {
        preferences.language == "system" ? Locale.preferredLanguages.first.map {
            Locale.Language(identifier: $0).languageCode?.identifier == "zh"
        } ?? false : preferences.language == "zh"
    }
    var isConnecting = true
    var isRefreshing = false
    var isScanningDisk = false
    var connectionError: String?
    var historyError: String?
    var now = Date()
    var testing = false
    var testState: MonitorState?
    var testError: String?
    var onStateUpdated: ((MonitorState?) -> Void)?
    var onPreferences: (() -> Void)?
    var onEvent: ((WorkerMessage) -> Void)?
    var showServers = UUID()
    enum SettingsDestination { case general, servers }
    var openSettings: ((SettingsDestination) -> Void)?
    private var config: URL { folder.appendingPathComponent("config.json") }
    private var loadFailed = false

    init(demoMode: Bool, dataDirectory: URL? = nil) {
        self.demoMode = demoMode
        let fm = FileManager.default
        folder = dataDirectory ?? (demoMode ? fm.temporaryDirectory.appendingPathComponent("LabMonitorDemo") :
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lab Monitor"))
        let original = fm.homeDirectoryForCurrentUser.appendingPathComponent("Projects/lab-monitor/lab_monitor.db")
        source = dataDirectory == nil && fm.fileExists(atPath: original.path) ? original.path : folder.appendingPathComponent("lab_monitor.db").path
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            if demoMode {
                let demo = ServerProfile(name: "Demo", host: "demo-node", user: "demo", home: "/home/demo")
                preferences.profiles = [demo]
                preferences.selected = demo.id
            } else if fm.fileExists(atPath: config.path) {
                preferences = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: config))
            }
        } catch {
            loadFailed = true
            connectionError = error.localizedDescription
        }
        let landing = preferences.landing == "last" ? UserDefaults.standard.string(forKey: "lm.section") : preferences.landing
        selectedSection = SidebarSection(rawValue: landing ?? "") ?? .overview
        let saved = HistoryRange(rawValue: UserDefaults.standard.integer(forKey: "lm.range")) ?? .hours24
        trendWindow = .preset(saved)
    }

    var snapshot: Snapshot? { state?.snapshot }
    var isStale: Bool {
        guard let state, let snapshot else { return false }
        return connectionError != nil || state.error != nil || state.stale ||
            now.timeIntervalSince1970 - (state.received ?? snapshot.timestamp) > Double(2 * (state.intervalS ?? 60) + 15)
    }
    enum LiveStatus { case online, stale, offline, connecting, unconfigured }
    var liveStatus: LiveStatus {
        if isConnecting && state == nil { return .connecting }
        if state?.error != nil || connectionError != nil { return .offline }
        if profile == nil { return .unconfigured }
        if isStale { return .stale }
        return state?.ok == true ? .online : .offline
    }
    var workflowSummary: WorkflowSummary { WorkflowSummary(snapshot?.workflows ?? []) }
    var diskAlertActive: Bool { snapshot?.disk.alert == true }

    func start() {
        guard !loadFailed else { isConnecting = false; onStateUpdated?(nil); return }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let before = self.liveStatus
                self.now = Date()
                if before != self.liveStatus { self.onStateUpdated?(self.state) }
            }
        }
        if !demoMode && !FileManager.default.fileExists(atPath: config.path) && FileManager.default.fileExists(atPath: source) {
            connect(inspect: true)
        } else {
            connect()
            if profile == nil { openSettings?(.servers) }
        }
    }

    func stop() {
        clockTask?.cancel()
        session = UUID()
        worker?.close()
        cancelTest()
        _ = Worker.drain()
    }

    @discardableResult
    func save(_ next: Preferences) -> Bool {
        guard !loadFailed else { return false }
        let restart = preferences.active != next.active || preferences.monitoring != next.monitoring
        if preferences.selected != next.selected && next.selected != nil && workflowSummary.total > 0 {
            let alert = NSAlert()
            alert.messageText = zh ? "仅监控当前选中的服务器" : "Only the selected server is monitored"
            alert.informativeText = zh ? "切换后原服务器暂停采样和通知，远程任务继续运行。" : "Sampling and alerts pause on the current server. Remote jobs keep running."
            alert.addButton(withTitle: zh ? "继续" : "Continue")
            alert.addButton(withTitle: zh ? "取消" : "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        do {
            if !demoMode { try next.write(to: config) }
            preferences = next
            if restart { connect() }
            onPreferences?()
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    func select(_ id: UUID) {
        guard id != profile?.id else { return }
        var next = preferences
        next.selected = id
        save(next)
    }

    func remove(_ id: UUID, deleteHistory: Bool) -> Bool {
        guard !demoMode else { return false }
        cancelTest()
        var next = preferences
        next.removeProfile(id)
        guard save(next) else { return false }
        if deleteHistory {
            let db = folder.appendingPathComponent("history/\(id.uuidString.lowercased()).db")
            var removed = Worker.drain(profileID: id)
            if removed {
                for suffix in ["", "-wal", "-shm", "-journal"] {
                    let path = db.path + suffix
                    guard FileManager.default.fileExists(atPath: path) else { continue }
                    do { try FileManager.default.removeItem(atPath: path) }
                    catch { removed = false; break }
                }
            }
            if !removed {
                let alert = NSAlert()
                alert.messageText = zh ? "已移除配置，历史文件未完全删除" : "Profile removed. Some history files remain."
                alert.informativeText = db.path
                alert.runModal()
            }
        }
        return true
    }

    private func connect(inspect: Bool = false) {
        cancelTest()
        session = UUID()
        let token = session
        worker?.close()
        worker = nil
        state = nil
        plots = [:]
        plot = nil
        requestID = nil
        loadingHistory = false
        workflowPage = nil
        workflowTarget = nil
        taskPageIndex = 0
        taskFilter = "all"
        sparklineHistory = []
        isRefreshing = false
        isScanningDisk = false
        connectionError = nil
        historyError = nil
        isConnecting = inspect || profile != nil
        onStateUpdated?(nil)
        guard isConnecting else { return }
        let process = Worker()
        worker = process
        let request = StartWorker(mode: inspect ? "inspect" : demoMode ? "demo" : "run",
                                  profile: profile, settings: preferences.monitoring, source: source)
        var invalidLines = 0
        do {
            try process.launch(request, in: folder) { [weak self] event in
                guard let self, token == self.session else { return }
                switch event {
                case .message(let msg):
                    invalidLines = 0
                    if let legacy = msg.legacy {
                        var next = self.preferences
                        next.profiles = [legacy]
                        next.selected = legacy.id
                        self.save(next)
                    } else if let id = msg.migrated, id == self.profile?.id {
                        var next = self.preferences
                        if next.finishMigration(id) {
                            do {
                                try next.write(to: self.config)
                                self.preferences = next
                            } catch {
                                self.connectionError = error.localizedDescription
                                self.worker?.close()
                            }
                        }
                    } else {
                        self.accept(msg)
                    }
                case .decodeError:
                    invalidLines += 1
                    if invalidLines == 1 { NSLog("Lab Monitor: invalid worker message ignored") }
                    if invalidLines >= 3 {
                        self.connectionError = self.zh ? "采集数据格式错误，请刷新重试。" : "Invalid monitoring data. Refresh to retry."
                        self.worker?.close()
                    }
                case .eof:
                    self.connectionError = self.connectionError ?? (self.zh ? "采集服务已停止" : "Monitoring service stopped")
                    self.isConnecting = false
                    self.isRefreshing = false
                    self.isScanningDisk = false
                    self.loadingHistory = false
                    self.worker = nil
                    self.onStateUpdated?(nil)
                }
            }
            if !inspect { requestRange() }
        } catch {
            connectionError = error.localizedDescription
            isConnecting = false
            worker = nil
            onStateUpdated?(nil)
        }
    }

    private func accept(_ msg: WorkerMessage) {
        if let failure = msg.fatal {
            connectionError = failure
            isConnecting = false
            onStateUpdated?(nil)
            worker?.close()
        }
        if let data = msg.state {
            state = data
            now = Date()
            isConnecting = false
            if msg.sampled == true { isRefreshing = false }
            if msg.scanned == true { isScanningDisk = false }
            onStateUpdated?(data)
            if msg.sampled == true && data.ok && (displayWindow != nil || selectedSection == .workflows) {
                requestRange()
            }
        }
        if let points = msg.sparkline { sparklineHistory = points }
        if let id = msg.requestID, id == requestID {
            loadingHistory = false
            historyError = msg.historyError
            if let data = msg.history, let window = displayWindow {
                plots[window] = CachedPlot(data: data, sampledAt: snapshot?.timestamp, pixels: pixels)
                plot = data
            }
            if let page = msg.workflows {
                workflowPage = page
                taskPageIndex = page.page
            }
        }
        if msg.event != nil { onEvent?(msg) }
    }

    func chartWidth(_ width: CGFloat) {
        // Avoid issuing a new query for every pixel during window resizing.
        let next = min(800, max(320, Int(width / 160) * 160))
        guard next != pixels else { return }
        pixels = next
        if selectedSection == .trends { requestRange() }
    }

    func openWorkflow(_ id: WorkflowInfo.ID) {
        workflowTarget = id
        selectedSection = .workflows
    }

    func tasks(status: String, page: Int = 0) {
        if taskFilter != status { workflowPage = nil }
        taskFilter = status
        taskPageIndex = page
        requestRange()
    }

    func historyWasPruned(_ id: UUID) {
        guard id == profile?.id else { return }
        plots = [:]
        plot = nil
        sparklineHistory = []
        workflowPage = nil
        taskPageIndex = 0
        try? worker?.send("pruned")
        requestRange()
    }

    // Storage shares the 24h cache without changing the user's Trends selection.
    private var displayWindow: TrendWindow? {
        switch selectedSection {
        case .trends: return trendWindow
        case .storage: return .preset(.hours24)
        default: return nil
        }
    }

    var diskThreshold: Double? {
        if let limit = snapshot?.disk.threshold { return limit }
        guard let limit = profile?.threshold, limit > 0 else { return nil }
        return Double(limit)
    }

    private func requestRange() {
        guard let worker else { return }
        let pending = requestID != nil && loadingHistory
        requestID = nil
        historyError = nil
        loadingHistory = false
        var request: HistoryRequest?
        if dashboardVisible, let window = displayWindow {
            let cached = plots[window]
            if plot?.id != cached?.data.id { plot = cached?.data }
            let fixedPast: Bool
            if case .dates(_, let end) = window { fixedPast = end < Date() }
            else { fixedPast = false }
            if cached == nil || cached?.pixels != pixels || (!fixedPast && cached?.sampledAt != snapshot?.timestamp) {
                request = window.request(pixels: pixels)
            }
        } else if dashboardVisible && selectedSection == .workflows {
            request = HistoryRequest(kind: "tasks", page: taskPageIndex, status: taskFilter)
        }
        guard let request else {
            if pending { try? worker.send(HistoryRequest(kind: "cancel")) }
            return
        }
        do {
            try worker.send(request)
            requestID = request.id
            loadingHistory = true
        } catch {
            historyError = error.localizedDescription
        }
    }

    func manualRefresh() async {
        guard !isRefreshing, !isConnecting, !loadFailed else { return }
        guard let worker else { connect(); return }
        do { try worker.send("refresh"); isRefreshing = true }
        catch { connectionError = error.localizedDescription }
    }

    func triggerDiskScan() async {
        guard let worker, !isScanningDisk else { return }
        do { try worker.send("scan"); isScanningDisk = true }
        catch { connectionError = error.localizedDescription }
    }

    func cancelTest() {
        tester?.close()
        tester = nil
        testing = false
        testState = nil
        testError = nil
    }

    func test(_ draft: ServerProfile) {
        cancelTest()
        guard draft.valid, !demoMode else { return }
        let candidate = Worker()
        tester = candidate
        testing = true
        do {
            var copy = preferences
            let profile = copy.saveProfile(draft)
            try candidate.launch(StartWorker(mode: "test", profile: profile, settings: preferences.monitoring, source: ""),
                                 in: folder) { [weak self, weak candidate] event in
                guard let self, let candidate, self.tester === candidate else { return }
                switch event {
                case .decodeError: return
                case .message(let msg):
                    guard msg.state != nil || msg.fatal != nil else { return }
                    self.testState = msg.state
                    self.testError = msg.fatal
                case .eof:
                    self.testError = self.zh ? "连接测试已中断" : "Test interrupted"
                }
                self.testing = false
                candidate.close()
                self.tester = nil
            }
        } catch {
            tester = nil
            testing = false
            testError = error.localizedDescription
        }
    }
}
