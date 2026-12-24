import Foundation
import Observation

@MainActor
@Observable
final class MonitorStore {
    let baseURL: URL
    let demoMode: Bool

    var state: MonitorState?
    var zoomStep = min(3, max(-1, UserDefaults.standard.integer(forKey: "lm.zoom"))) {
        didSet { UserDefaults.standard.set(zoomStep, forKey: "lm.zoom") }
    }
    var historyEnd = Date()
    var history: [HistoryPoint] = []
    var historyStats: [String: [Double]] = [:]
    var sparklineHistory: [HistoryPoint] = []

    var selectedSection: SidebarSection = .overview {
        didSet { UserDefaults.standard.set(selectedSection.rawValue, forKey: "lm.section") }
    }

    var selectedRange: HistoryRange = .hours24 {
        didSet {
            history = []
            historyStats = [:]
            UserDefaults.standard.set(selectedRange.rawValue, forKey: "lm.range")
            Task { await fetchHistory() }
        }
    }

    let zh = Locale.preferredLanguages.first.map {
        Locale.Language(identifier: $0).languageCode?.identifier == "zh"
    } ?? false

    var isConnecting: Bool = true
    var isRefreshing: Bool = false
    var isScanningDisk: Bool = false
    var connectionError: String?
    var historyError: String?
    var scanErrorMessage: String?

    var now: Date = Date()

    var onStateUpdated: ((MonitorState?) -> Void)?

    private var pollTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var requestSeq: Int = 0
    private var historySeq: Int = 0

    init(baseURL: URL, demoMode: Bool) {
        self.baseURL = baseURL
        self.demoMode = demoMode

        if let savedSection = UserDefaults.standard.string(forKey: "lm.section"),
           let sec = SidebarSection(rawValue: savedSection) {
            self.selectedSection = sec
        }
        let savedRange = UserDefaults.standard.integer(forKey: "lm.range")
        if let range = HistoryRange(rawValue: savedRange) {
            self.selectedRange = range
        }
    }

    // MARK: - Computed Telemetry Status

    var snapshot: Snapshot? { state?.snapshot }

    var isStale: Bool {
        guard let state, state.snapshot != nil else { return false }
        if state.error != nil || state.stale { return true }
        let ref = state.received ?? state.snapshot?.timestamp ?? 0
        let age = now.timeIntervalSince1970 - ref
        let limit = Double(2 * (state.intervalS ?? 60) + 15)
        return ref > 0 && age > limit
    }

    enum LiveStatus {
        case online, stale, offline, connecting
    }

    var liveStatus: LiveStatus {
        if isConnecting && state == nil { return .connecting }
        if state?.error != nil || connectionError != nil { return .offline }
        if isStale { return .stale }
        if state?.ok == true { return .online }
        return .connecting
    }

    var activeWorkflowCount: Int {
        snapshot?.workflows?.count ?? 0
    }

    var diskAlertActive: Bool {
        snapshot?.disk.alert == true
    }

    var hasWorkflowError: Bool {
        snapshot?.workflows?.contains(where: { $0.status == "error" }) == true
    }

    // MARK: - Lifecycle

    func start() {
        stop()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.now = Date()
            }
        }
        pollTask = Task { [weak self] in
            await self?.runPollLoop()
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        clockTask?.cancel()
        clockTask = nil
    }

    private func runPollLoop() async {
        await fetchSnapshot()
        while !Task.isCancelled {
            let delay = nextPollDelaySeconds()
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled { break }
            await fetchSnapshot()
        }
    }

    private func nextPollDelaySeconds() -> Double {
        guard let state else { return 3.0 }
        if state.error != nil { return 10.0 }
        if state.snapshot == nil || state.diskScanning == true { return 2.0 }
        let interval = Double(state.intervalS ?? 60)
        if let received = state.received, received > 0 {
            let untilNext = interval + 1.0 + received - Date().timeIntervalSince1970
            return max(2.0, min(interval, untilNext))
        }
        return interval
    }

    // MARK: - API Actions

    func fetchSnapshot() async {
        requestSeq += 1
        let seq = requestSeq
        do {
            let decoded: MonitorState = try await request(path: "api/snapshot", method: "GET", body: nil, timeout: 35)
            guard seq == requestSeq else { return }
            applyState(decoded)
            await fetchHistory()
            if selectedRange != .hours6 {
                await fetchSparklineHistory()
            } else {
                sparklineHistory = history
            }
        } catch {
            guard seq == requestSeq else { return }
            connectionError = error.localizedDescription
            isConnecting = false
            onStateUpdated?(state)
        }
    }

    func manualRefresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        requestSeq += 1
        let seq = requestSeq
        defer { isRefreshing = false }
        do {
            let decoded: MonitorState = try await request(path: "api/refresh", method: "POST", body: Data("{}".utf8), timeout: 35)
            guard seq == requestSeq else { return }
            applyState(decoded)
            await fetchHistory()
            if selectedRange != .hours6 {
                await fetchSparklineHistory()
            } else {
                sparklineHistory = history
            }
        } catch {
            guard seq == requestSeq else { return }
            connectionError = error.localizedDescription
            onStateUpdated?(state)
        }
    }

    func triggerDiskScan() async {
        guard !isScanningDisk && state?.diskScanning != true else { return }
        isScanningDisk = true
        scanErrorMessage = nil
        defer { isScanningDisk = false }
        do {
            var req = URLRequest(url: baseURL.appendingPathComponent("api/disk-scan"))
            req.httpMethod = "POST"
            req.timeoutInterval = 315
            req.setValue("1", forHTTPHeaderField: "X-Lab-Monitor")
            req.httpBody = Data("{}".utf8)
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                scanErrorMessage = "HTTP \(http.statusCode)"
            }
        } catch {
            scanErrorMessage = error.localizedDescription
        }
        await fetchSnapshot()
    }

    func fetchHistory() async {
        historySeq += 1
        let seq = historySeq
        let hours = selectedRange.rawValue
        do {
            let decoded: HistoryResponse = try await request(path: "api/history?hours=\(hours)", method: "GET", body: nil, timeout: 20)
            guard seq == historySeq else { return }
            historyEnd = Date()
            history = decoded.points
            historyStats = decoded.stats ?? [:]
            historyError = nil
            if selectedRange == .hours6 {
                sparklineHistory = decoded.points
            }
        } catch {
            guard seq == historySeq else { return }
            historyError = zh ? "历史数据不可用" : "History unavailable"
        }
    }

    private func fetchSparklineHistory() async {
        if let decoded: HistoryResponse = try? await request(path: "api/history?hours=6", method: "GET", body: nil, timeout: 15) {
            sparklineHistory = decoded.points
        }
    }

    private func applyState(_ decoded: MonitorState) {
        state = decoded
        connectionError = nil
        isConnecting = false
        now = Date()
        onStateUpdated?(decoded)
    }

    private func request<T: Decodable>(path: String, method: String, body: Data?, timeout: TimeInterval) async throws -> T {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = timeout
        req.setValue("1", forHTTPHeaderField: "X-Lab-Monitor")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "LabMonitor", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
