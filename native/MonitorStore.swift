import AppKit
import Observation

// Each selection owns a pair of inherited pipes. There is no network listener.
struct StartWorker: Encodable {
    let mode: String
    let profile: ServerProfile?
    let settings: Monitoring
    let source: String
}

@MainActor
final class Worker {
    enum Event { case message(WorkerMessage), decodeError, eof(Int32) }
    private static var running: [ObjectIdentifier: Worker] = [:]
    private var profileID: UUID?
    private var closing = false
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    func launch(_ start: StartWorker, in folder: URL, receive: @escaping @MainActor (Event) -> Void) throws {
        profileID = start.profile?.id
        process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("monitor-service")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = folder
        try process.run()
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
                    DispatchQueue.main.async { if !self.closing { receive(event) } }
                }
            }
            if !pending.isEmpty { DispatchQueue.main.async { if !self.closing { receive(.decodeError) } } }
            DispatchQueue.main.async { self.close() }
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
    var historyEnd = Date()
    var history: [HistoryPoint] = []
    var cards: [String: Int] = [:]
    var historyStats: [String: [Double]] = [:]
    var sparklineHistory: [HistoryPoint] = []
    var selectedSection: SidebarSection = .overview {
        didSet {
            if !demoMode { UserDefaults.standard.set(selectedSection.rawValue, forKey: "lm.section") }
            requestRange()
        }
    }
    var selectedRange: HistoryRange = .hours24 {
        didSet {
            history = []
            historyStats = [:]
            cards = [:]
            if !demoMode { UserDefaults.standard.set(selectedRange.rawValue, forKey: "lm.range") }
            requestRange()
        }
    }
    var ranges: [HistoryRange] {
        HistoryRange.allCases.filter { $0.rawValue <= preferences.monitoring.days * 24 }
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
    var openSettings: (() -> Void)?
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
        selectedRange = ranges.contains(saved) ? saved : .hours24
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
    var activeWorkflowCount: Int { snapshot?.workflows?.count ?? 0 }
    var diskAlertActive: Bool { snapshot?.disk.alert == true }
    var hasWorkflowError: Bool { snapshot?.workflows?.contains(where: { $0.status == "error" }) == true }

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
            if profile == nil { openSettings?() }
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
        if preferences.selected != next.selected && next.selected != nil && activeWorkflowCount > 0 {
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
            if !ranges.contains(selectedRange) { selectedRange = .hours24 }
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
        history = []
        historyStats = [:]
        sparklineHistory = []
        cards = [:]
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
                    self.worker = nil
                    self.onStateUpdated?(nil)
                }
            }
            if !inspect && selectedSection == .trends { requestRange() }
        } catch {
            connectionError = error.localizedDescription
            isConnecting = false
            worker = nil
            onStateUpdated?(nil)
        }
    }

    private func accept(_ msg: WorkerMessage) {
        if let failure = msg.fatal { connectionError = failure; isConnecting = false; onStateUpdated?(nil) }
        if let data = msg.state {
            state = data
            now = Date()
            isConnecting = false
            if msg.sampled == true { isRefreshing = false }
            if msg.scanned == true { isScanningDisk = false }
            onStateUpdated?(data)
        }
        if let data = msg.history {
            if data.hours == 6 { sparklineHistory = data.points }
            if Int(data.hours) == selectedRange.rawValue {
                historyEnd = Date()
                history = data.points
                historyStats = data.stats ?? [:]
                cards = data.cards
                historyError = nil
            }
        }
        if let error = msg.historyError { historyError = error }
        if msg.event != nil { onEvent?(msg) }
    }

    private func requestRange() {
        try? worker?.send(selectedSection == .trends ? selectedRange.rawValue : 0)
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
