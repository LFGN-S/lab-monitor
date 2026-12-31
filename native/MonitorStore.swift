import AppKit
import Observation

// Each selection owns a pair of inherited pipes. There is no network listener.
struct StartWorker: Encodable {
    let mode: String
    let profile: ServerProfile?
    let settings: Monitoring
    var operation: ArchiveOperation?
}

// Only these codes can reach disk. Raw stderr, paths, profile identifiers,
// exception messages and process arguments never enter the writer.
struct WorkerDiagnostics {
    enum Code: String {
        case timeout, dns, refused, network, auth, key, keyPermissions, changed, unknownHost, identity, configuration
        case sampleFailed, recovered, database, databaseRecovered, clockConflict, partialScan, scanFailed, scanTimeout, historyFailed
        case invalidMessage, workerFault, unexpectedExit, launchFailed
    }
    private static let queue = DispatchQueue(label: "monitor.diagnostics", qos: .utility)
    private let directory: URL
    private var failed = false
    private var lastStorageError: String?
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
            if state.ok, state.storageError != lastStorageError {
                code = state.storageError == nil ? .databaseRecovered : (state.storageError == "clockConflict" ? .clockConflict : .database)
                lastStorageError = state.storageError
            }
            failed = !state.ok
        } else if code == nil {
            if msg.fatal != nil { code = .workerFault }
            else if msg.scanned == true && msg.state?.diskError != nil { code = .scanFailed }
            else if msg.scanned == true && msg.state?.diskScan?.partial == true { code = .partialScan }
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

enum TrendTarget: Hashable {
    case cpu, memory, load, gpu(String)
}

@MainActor
@Observable
final class MonitorStore {
    let demoMode: Bool
    let folder: URL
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
    private struct PlotKey: Equatable {
        let window: TrendWindow
        let pixels: Int
        let revision: Int?
        let sampledAt: Double?
        let closed: Bool

        init(_ window: TrendWindow, pixels: Int, revision: Int?, sampledAt: Double?) {
            self.window = window
            self.pixels = window == .storageWeek ? 480 : pixels
            self.revision = revision
            // Refresh across midnight, then stop invalidating a completed date range.
            if case .dates(_, let end) = window, end < Date() {
                closed = true
                self.sampledAt = sampledAt.flatMap { $0 < end.timeIntervalSince1970 ? $0 : nil }
            } else {
                closed = false
                self.sampledAt = sampledAt
            }
        }
    }
    @ObservationIgnored private var plots: [TrendWindow: (key: PlotKey, data: HistoryResponse)] = [:]
    private var pendingHistory: (request: HistoryRequest, key: PlotKey?, sampleID: String?)?
    @ObservationIgnored private var pixels = 480
    private(set) var plot: HistoryResponse?
    private(set) var trendTarget: TrendTarget?
    private(set) var gpuPair: [String] = []
    private var gpuKey: String? { profile.map { "lm.gpuPair." + $0.id.uuidString } }

    private func chooseGPUs(_ data: HistoryResponse?) {
        guard gpuPair.isEmpty, let data, data.cards.count > 2, let devices = snapshot?.gpus else { return }
        gpuPair = data.comparison(preferred: [], live: devices)
    }

    func openTrend(_ target: TrendTarget?) {
        trendTarget = target
        selectedSection = .trends
    }

    // Visiting a GPU from Overview must not overwrite a saved comparison.
    func displayedGPUs(_ data: HistoryResponse) -> [String] {
        var pair = data.comparison(preferred: gpuPair)
        if case let .gpu(id) = trendTarget, data.cards[id] != nil, !pair.contains(id), pair.count == 2 {
            pair[1] = id
        }
        return pair
    }

    func compareGPU(_ id: String, at slot: Int) {
        guard let plot, plot.cards[id] != nil else { return }
        var pair = displayedGPUs(plot)
        guard pair.indices.contains(slot) else { return }
        trendTarget = nil
        if let i = pair.firstIndex(of: id) { pair.swapAt(i, slot) }
        else { pair[slot] = id }
        gpuPair = pair
        if !demoMode, let key = gpuKey { UserDefaults.standard.set(pair, forKey: key) }
    }
    var loadingHistory: Bool { pendingHistory != nil }
    private(set) var workflowPage: WorkflowPage?
    // Current shows five rows from the same page that View all opens.
    private var firstWorkflowPage: (sampleID: String?, page: WorkflowPage)?
    var recentWorkflows: [RecentWorkflow] {
        firstWorkflowPage.map { Array($0.page.rows.prefix(5)) } ?? []
    }
    private(set) var lastCompleted: RecentWorkflow?
    private(set) var taskFilter = "all"
    private(set) var historyQuery = ""
    private(set) var taskDates: CalendarRange?
    private(set) var outcomeTargets: [OutcomeTarget]?
    private(set) var notifiedRuns: [String]?
    @ObservationIgnored private var pendingNotice: NoticeRoute?
    private(set) var currentTasks: CurrentTasks?
    private(set) var processError = false
    @ObservationIgnored private var processRequest: ProcessRequest?
    var userQuery = ""
    var userSort: UserSortColumn = .cores
    var userAscending = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    var taskView: TaskView = .current {
        didSet {
            guard oldValue != taskView else { return }
            if taskView != .current { workflowTarget = nil }
            if selectedSection == .workflows { updatePage() }
        }
    }
    private var taskPageIndex = 0
    @ObservationIgnored var dashboardVisible = true {
        didSet { if dashboardVisible != oldValue { updatePage() } }
    }
    private(set) var workflowTarget: WorkflowInfo.ID?
    var selectedSection: SidebarSection = .overview {
        didSet {
            guard oldValue != selectedSection else { return }
            if selectedSection != .workflows { workflowTarget = nil }
            if selectedSection != .trends { trendTarget = nil }
            if !demoMode { UserDefaults.standard.set(selectedSection.rawValue, forKey: "lm.section") }
            updatePage()
        }
    }
    var trendWindow: TrendWindow = .preset(.hours24) {
        didSet {
            guard oldValue != trendWindow else { return }
            if case .dates = oldValue { plots[oldValue] = nil }
            if case .preset(let range) = trendWindow, !demoMode {
                UserDefaults.standard.set(range.rawValue, forKey: "lm.range")
            }
            if selectedSection == .trends { requestRange() }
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
    private var databaseUnavailable = false
    var historyError: String?
    private(set) var staleByClock = false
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
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lab Monitor/V4"))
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
        guard let state, snapshot != nil else { return false }
        return connectionError != nil || state.error != nil || state.stale || staleByClock
    }
    enum LiveStatus { case online, stale, offline, connecting, unconfigured, localError }
    var liveStatus: LiveStatus {
        if databaseUnavailable || loadFailed { return .localError }
        if isConnecting && state == nil { return .connecting }
        if state?.error != nil || connectionError != nil { return .offline }
        if profile == nil { return .unconfigured }
        if isStale { return .stale }
        return state?.ok == true ? .online : .offline
    }
    var workflowSummary: WorkflowSummary { WorkflowSummary(snapshot?.workflows ?? []) }
    var diskAlertActive: Bool { snapshot?.disk.alert == true }

    func checkFreshness(at now: Date = Date()) {
        let before = liveStatus
        let expired = (state?.received ?? snapshot?.timestamp).map {
            now.timeIntervalSince1970 - $0 > Double(2 * (state?.intervalS ?? 60) + 15)
        } ?? false
        if expired != staleByClock { staleByClock = expired }
        if before != liveStatus { onStateUpdated?(state) }
    }

    func start() {
        guard !loadFailed else { isConnecting = false; onStateUpdated?(nil); return }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                self.checkFreshness()
            }
        }
        connect()
        if profile == nil { openSettings?(.servers) }
    }

    func stop() {
        clockTask?.cancel()
        searchTask?.cancel()
        session = UUID()
        worker?.close()
        cancelTest()
        _ = Worker.drain()
    }

    @discardableResult
    func save(_ next: Preferences) -> Bool {
        guard !loadFailed else { return false }
        let sameWorker = preferences.active.flatMap { old in next.active.map { old.sameWorker(as: $0) } }
            ?? (preferences.active == nil && next.active == nil)
        let restart = !sameWorker || preferences.monitoring != next.monitoring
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
        UserDefaults.standard.removeObject(forKey: "lm.gpuPair." + id.uuidString)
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

    private func connect() {
        cancelTest()
        session = UUID()
        let token = session
        worker?.close()
        worker = nil
        state = nil
        trendTarget = nil
        gpuPair = []
        if !demoMode, let key = gpuKey, let pair = UserDefaults.standard.stringArray(forKey: key),
           pair.count == 2, pair[0] != pair[1] { gpuPair = pair }
        staleByClock = false
        searchTask?.cancel()
        processRequest = nil
        currentTasks = nil
        processError = false
        taskView = .current
        userQuery = ""
        userSort = .cores
        userAscending = false
        historyQuery = ""
        taskDates = nil
        outcomeTargets = nil
        notifiedRuns = nil
        pendingNotice = nil
        plots = [:]
        plot = nil
        pendingHistory = nil
        workflowPage = nil
        firstWorkflowPage = nil
        lastCompleted = nil
        workflowTarget = nil
        taskPageIndex = 0
        taskFilter = "all"
        isRefreshing = false
        isScanningDisk = false
        connectionError = nil
        databaseUnavailable = false
        historyError = nil
        isConnecting = profile != nil
        onStateUpdated?(nil)
        guard isConnecting else { return }
        let process = Worker()
        worker = process
        let request = StartWorker(mode: demoMode ? "demo" : "run",
                                  profile: profile, settings: preferences.monitoring)
        var invalidLines = 0
        do {
            try process.launch(request, in: folder) { [weak self] event in
                guard let self, token == self.session else { return }
                switch event {
                case .message(let msg):
                    invalidLines = 0
                    self.accept(msg)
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
                    self.pendingHistory = nil
                    self.processRequest = nil
                    self.worker = nil
                    self.onStateUpdated?(nil)
                }
            }
            updatePage()
        } catch {
            connectionError = error.localizedDescription
            isConnecting = false
            worker = nil
            onStateUpdated?(nil)
        }
    }

    private func accept(_ msg: WorkerMessage) {
        if let failure = msg.fatal {
            databaseUnavailable = msg.diagnostic == "database"
            connectionError = databaseUnavailable ?
                (zh ? "无法打开本地历史，采样已暂停。请检查可用空间并重试。" :
                 "Could not open local history. Sampling paused. Check local disk space and retry.") : failure
            isConnecting = false
            onStateUpdated?(nil)
            worker?.close()
        }
        if let data = msg.state {
            state = data
            if selectedSection == .trends { chooseGPUs(plot) }
            checkFreshness()
            isConnecting = false
            if msg.sampled == true { isRefreshing = false }
            if msg.sampled == true, let route = pendingNotice {
                pendingNotice = nil
                navigate(route)
            }
            if msg.scanned == true { isScanningDisk = false }
            onStateUpdated?(data)
            if msg.sampled == true && data.ok && selectedSection != .users {
                updatePage()
            }
        }
        if let request = processRequest, msg.requestID == request.id {
            processRequest = nil
            if msg.processError != true, let snap = snapshot, request.sampleID == snap.sampleID, let rows = msg.processes {
                currentTasks = CurrentTasks(workflows: snap.prioritizedWorkflows, rows: rows)
            } else {
                currentTasks = nil
                processError = true
            }
        }
        if let pending = pendingHistory, msg.requestID == pending.request.id {
            pendingHistory = nil
            historyError = msg.historyError
            if selectedSection == .overview { lastCompleted = msg.lastCompleted }
            if let data = msg.history, let key = pending.key {
                chooseGPUs(data)
                plots[key.window] = (key, data)
                plot = data
            }
            if pending.request.isFirstWorkflowPage {
                firstWorkflowPage = msg.workflows.map { (pending.sampleID, $0) }
            }
            if taskView == .history, let page = msg.workflows {
                workflowPage = page
                taskPageIndex = page.page
            } else if selectedSection == .workflows, taskView == .history, msg.historyError != nil {
                workflowPage = nil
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

    func openCurrent(_ workflow: WorkflowInfo.ID? = nil) {
        taskView = .current
        workflowTarget = workflow
        selectedSection = .workflows
    }

    func finishReveal() { workflowTarget = nil }

    private func updatePage() {
        searchTask?.cancel()
        if dashboardVisible && selectedSection == .workflows && taskView == .current {
            requestProcesses()
        } else {
            processRequest = nil
            currentTasks = nil
            processError = false
        }
        requestRange()
    }

    func requestProcesses() {
        guard dashboardVisible, selectedSection == .workflows, taskView == .current,
              let worker, let sampleID = snapshot?.sampleID, processRequest?.sampleID != sampleID else { return }
        let request = ProcessRequest(sampleID: sampleID)
        processRequest = request
        processError = false
        do {
            try worker.send(request)
        } catch {
            processRequest = nil
            currentTasks = nil
            processError = true
        }
    }

    func searchHistory(_ text: String) {
        guard historyQuery != text else { return }
        historyQuery = text
        taskPageIndex = 0
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard let self, self.taskView == .history else { return }
            self.requestRange()
        }
    }

    func filterDates(_ range: CalendarRange?) {
        taskDates = range
        tasks(status: taskFilter)
    }

    func showResults(_ targets: [OutcomeTarget] = [], status: String = "all", runs: [String] = []) {
        historyQuery = ""
        taskDates = nil
        outcomeTargets = targets.isEmpty ? nil : targets
        notifiedRuns = runs.isEmpty ? nil : runs
        taskFilter = status
        taskPageIndex = 0
        workflowPage = targets.isEmpty && runs.isEmpty && status == "all" ? firstWorkflowPage?.page : nil
        let repeatRequest = selectedSection == .workflows && taskView == .history
        taskView = .history
        selectedSection = .workflows
        if repeatRequest { requestRange() }
    }

    // Do not change monitoring scope in response to a notification.
    func navigate(_ route: NoticeRoute) {
        guard route.profile == profile?.id else { openSettings?(.servers); return }
        switch route.event {
        case "disk": selectedSection = .storage
        case "ruleError":
            if isConnecting { pendingNotice = route; return }
            if let id = route.runs.first(where: { id in snapshot?.workflows?.contains { $0.id == id } == true }) {
                openCurrent(id)
            } else { showResults(runs: route.runs) }
        case "completed", "failed", "interrupted": showResults(route.outcomes, status: route.event)
        default: selectedSection = .overview
        }
    }

    func tasks(status: String, page: Int = 0) {
        searchTask?.cancel()
        taskFilter = status
        taskPageIndex = page
        requestRange()
    }

    func historyWasPruned(_ id: UUID) {
        guard id == profile?.id else { return }
        plots = [:]
        plot = nil
        workflowPage = nil
        firstWorkflowPage = nil
        lastCompleted = nil
        taskPageIndex = 0
        try? worker?.send("pruned")
        requestRange()
    }

    // Reuse matching plots without changing the other page's time range.
    private var displayWindow: TrendWindow? {
        switch selectedSection {
        case .trends: return trendWindow
        case .storage: return .storageWeek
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
        var request: HistoryRequest?
        var plotKey: PlotKey?
        if dashboardVisible, let window = displayWindow {
            let key = PlotKey(window, pixels: pixels, revision: state?.revision, sampledAt: snapshot?.timestamp)
            if pendingHistory?.key == key { return }
            let cached = plots[window]
            if plot?.id != cached?.data.id { plot = cached?.data }
            if cached?.key != key {
                plotKey = key
                request = window.request(pixels: key.pixels)
            }
        } else if dashboardVisible && selectedSection == .workflows && taskView == .current && snapshot != nil {
            request = HistoryRequest(kind: "tasks", page: 0, status: "all")
        } else if dashboardVisible && selectedSection == .workflows && taskView == .history {
            request = HistoryRequest(kind: "tasks", page: taskPageIndex,
                                     start: taskDates?.start.timeIntervalSince1970,
                                     end: taskDates?.end.timeIntervalSince1970, status: taskFilter,
                                     query: historyQuery, targets: outcomeTargets, runs: notifiedRuns)
        } else if dashboardVisible && selectedSection == .overview && snapshot?.hasNoActiveTasks == true {
            request = HistoryRequest(kind: "lastCompleted")
        }
        historyError = nil
        if request?.isFirstWorkflowPage == true, let first = firstWorkflowPage {
            if taskView == .history { workflowPage = first.page }
            if let sampleID = snapshot?.sampleID, first.sampleID == sampleID { request = nil }
        }
        guard let request else {
            if loadingHistory {
                pendingHistory = nil
                try? worker.send(HistoryRequest(kind: "cancel"))
            }
            return
        }
        do {
            try worker.send(request)
            pendingHistory = (request, plotKey, snapshot?.sampleID)
        } catch {
            pendingHistory = nil
            if selectedSection == .workflows && taskView == .history { workflowPage = nil }
            historyError = error.localizedDescription
        }
    }

    func resumeMonitoring() {
        guard !demoMode, !isRefreshing, !isConnecting, state?.paused != true,
              profile != nil, let worker else { return }
        try? worker.send("resume")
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
            try candidate.launch(StartWorker(mode: "test", profile: profile, settings: preferences.monitoring),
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
