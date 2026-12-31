import Foundation

// MARK: - API Response Models

struct MonitorState: Decodable {
    let ok: Bool
    let stale: Bool
    let received: Double?
    let home: String?
    let errorKind: String?
    let storageError: String?
    let savedAt: Double?
    let revision: Int?
    let paused: Bool?
    let retry: Int?
    let diskError: String?
    let error: String?
    let demo: Bool
    let intervalS: Int?
    let probeMs: Int?
    let snapshot: Snapshot?
    let diskScan: DiskScan?
    let diskScanning: Bool?

    var homeUsedGb: Double? {
        guard let disk = snapshot?.disk, disk.homeVolume == true, let scan = diskScan,
              let home, !home.isEmpty, scan.path == home, let size = scan.totalGb,
              size >= 0, size <= disk.usedGb else { return nil }
        return size
    }

    enum CodingKeys: String, CodingKey {
        case ok, stale, received, home, errorKind, paused, retry, error, demo, snapshot, storageError, savedAt, revision
        case diskError = "disk_error"
        case intervalS = "interval_s"
        case probeMs = "probe_ms"
        case diskScan = "disk_scan"
        case diskScanning = "disk_scanning"
    }
}

struct Snapshot: Decodable {
    let timestamp: Double
    let hostname: String
    let user: String
    let uptimeS: Double
    let loadAvg: [Double]
    let cpu: CPUMetrics
    let memory: MemoryMetrics
    let disk: DiskMetrics
    let home, os, cpuName, tools, gpuStatus: String?
    let gpus: [GPUMetrics]?
    let workflows: [WorkflowInfo]?
    let users: [UserUsage]?
    let sampleID: String?
    let otherCount: Int?
    let otherPreview: [LiveProcess]?

    var hasNoActiveTasks: Bool { workflows?.isEmpty == true && otherCount == 0 }

    var prioritizedWorkflows: [WorkflowInfo] {
        let rows = workflows ?? []
        return rows.filter(\.hasWarning) + rows.filter { !$0.hasWarning }
    }

    enum CodingKeys: String, CodingKey {
        case home, os, cpuName, tools, gpuStatus
        case timestamp, hostname, user, cpu, memory, disk, gpus, workflows, users, sampleID, otherCount, otherPreview
        case uptimeS = "uptime_s"
        case loadAvg = "load_avg"
    }
}

// Personal RSS may double-count shared pages. Never enlarge host usage to fit it.
struct UsageSplit {
    let used: Double
    let mine: Double?

    init(usedPercent: Double, personal: Double?, total: Double) {
        used = min(100, max(0, usedPercent))
        if let personal, personal >= 0, total > 0, personal / total * 100 <= used + 0.05 {
            mine = min(used, personal / total * 100)
        } else {
            mine = nil
        }
    }

    func summary(_ label: String, zh: Bool) -> String {
        func pct(_ x: Double) -> String { String(format: "%.2f%%", x) }
        let free = (zh ? "空闲 " : "Free ") + pct(100 - used)
        guard let mine else { return label + " — · " + (zh ? "已用 " : "Used ") + pct(used) + " · " + free }
        return label + " " + pct(mine) + (zh ? " · 其他 " : " · Other ") + pct(used - mine) + " · " + free
    }
}

struct CPUMetrics: Decodable {
    let totalCores: Int
    let mineCores: Double
    let othersCores: Double
    let estimated: Bool?
    let busyPct: Double
    let iowaitPct: Double?

    var usedCores: Double { mineCores + othersCores }

    enum CodingKeys: String, CodingKey {
        case totalCores = "total_cores"
        case mineCores = "mine_cores"
        case othersCores = "others_cores"
        case estimated
        case busyPct = "busy_pct"
        case iowaitPct = "iowait_pct"
    }
}

struct MemoryMetrics: Decodable {
    let totalGb: Double
    let mineGb: Double
    let usedGb: Double
    let swapTotal: Double?
    let swapUsed: Double?

    var usedPct: Double {
        guard totalGb > 0 else { return 0 }
        return (usedGb / totalGb) * 100.0
    }

    enum CodingKeys: String, CodingKey {
        case totalGb = "total_gb"
        case mineGb = "mine_gb"
        case usedGb = "used_gb"
        case swapTotal = "swap_total"
        case swapUsed = "swap_used"
    }
}

struct DiskMetrics: Decodable {
    let homeVolume: Bool?
    let available: Bool?
    let issue: String?
    let threshold: Double?
    let mount: String
    let totalGb: Double
    let usedGb: Double
    let freeGb: Double
    let usedPct: Double
    let alert: Bool
    let changes: [String: Double?]?
    let changeAges: [String: Double]?

    enum CodingKeys: String, CodingKey {
        case mount, alert, changes, changeAges, available, issue, threshold, homeVolume
        case totalGb = "total_gb"
        case usedGb = "used_gb"
        case freeGb = "free_gb"
        case usedPct = "used_pct"
    }

    func unavailable(_ zh: Bool) -> String {
        if issue == "missingTimeout" {
            return zh ? "缺少 timeout，已跳过磁盘采样" : "Disk sampling requires timeout"
        }
        return zh ? "磁盘读数不可用" : "Storage reading unavailable"
    }

    func alertDescription(limit: Double?, zh: Bool) -> String {
        guard let limit, limit >= freeGb else { return zh ? "剩余空间紧张" : "Low free space" }
        let difference = limit - freeGb
        let shortfall = difference < 0.1 ? "<0.1 GiB" : Fmt.gib(difference)
        return zh ? "低于阈值 \(shortfall)" : "\(shortfall) below limit"
    }

    var usageLabel: String {
        if usedPct >= 100 && freeGb > 0 { return ">99.99%" }
        return String(format: "%.2f%%", usedPct)
    }
}

enum TaskView: String, CaseIterable {
    case current, history

    func label(_ zh: Bool) -> String {
        self == .current ? (zh ? "当前" : "Current") : (zh ? "工作流历史" : "Workflow history")
    }
}

struct ProcessRequest: Encodable {
    let kind = "processes"
    let id = UUID()
    let sampleID: String
}

struct LiveProcess: Decodable, Identifiable {
    struct Device: Decodable {
        let index: Int
        let mib: Double?
    }
    let pid: Int
    let stat, workflow: String?
    let stamp: String
    let args: String?
    let shortCmd: String
    let cores, rssGb: Double
    let etimes: Int?
    let devices: [String: Device]
    let active: Bool
    var id: String { "\(pid):\(stamp)" }
    var cards: [Device] { devices.values.sorted { $0.index < $1.index } }

    var vram: Double? {
        guard !devices.isEmpty, devices.values.allSatisfy({ $0.mib != nil }) else { return nil }
        return devices.values.compactMap(\.mib).reduce(0, +)
    }

    func matches(_ text: String) -> Bool {
        text.isEmpty || String(pid).contains(text) || shortCmd.localizedCaseInsensitiveContains(text)
    }

    enum CodingKeys: String, CodingKey {
        case pid, stat, workflow, stamp, args, cores, etimes, devices, active
        case rssGb = "rss_gb", shortCmd = "short_cmd"
    }
}

enum ProcessSort {
    case cores, rss, vram, elapsed

    private func value(_ row: LiveProcess) -> Double? {
        switch self {
        case .cores: return row.cores
        case .rss: return row.rssGb
        case .vram: return row.vram
        case .elapsed: return row.etimes.map(Double.init)
        }
    }

    func sorted(_ rows: [LiveProcess], ascending: Bool) -> [LiveProcess] {
        rows.sorted { a, b in
            let lhs = value(a), rhs = value(b)
            if lhs == rhs { return a.pid < b.pid }
            guard let lhs else { return false }
            guard let rhs else { return true }
            return ascending ? lhs < rhs : lhs > rhs
        }
    }
}

// A process belongs to one outermost run or to the independent list, never both.
struct CurrentTasks {
    let workflows: [WorkflowInfo]
    private(set) var members: [String: [LiveProcess]] = [:]
    private(set) var other: [LiveProcess] = []

    init(workflows: [WorkflowInfo], rows: [LiveProcess]) {
        self.workflows = workflows
        for row in rows {
            if let run = row.workflow { members[run, default: []].append(row) }
            else { other.append(row) }
        }
    }

    func workflows(matching text: String) -> [WorkflowInfo] {
        guard !text.isEmpty else { return workflows }
        return workflows.filter { wf in
            wf.matches(text) || members[wf.id]?.contains { $0.matches(text) } == true
        }
    }

    func processes(matching text: String, showAll: Bool) -> [LiveProcess] {
        other.filter { (showAll || !text.isEmpty || $0.active) && $0.matches(text) }
    }
}

struct GPUMetrics: Decodable, Identifiable {
    let uuid: String?
    let index: Int
    let name: String
    let utilPct: Double?
    let usedMib: Double?
    let mineMib: Double?
    let totalMib: Double?
    let tempC: Double?
    let watts: Double?
    let limitW: Double?
    struct Owner: Decodable {
        let user: String?
        let mib: Double?
    }
    let owners: [Owner]?

    var id: Int { index }

    var shortName: String {
        name.replacingOccurrences(of: "NVIDIA ", with: "")
    }

    enum CodingKeys: String, CodingKey {
        case index, name, owners, watts, uuid
        case utilPct = "util_pct"
        case usedMib = "used_mib"
        case mineMib = "mine_mib"
        case totalMib = "total_mib"
        case tempC = "temp_c"
        case limitW = "limit_w"
    }
}

struct WorkflowInfo: Decodable, Identifiable {
    let pid: Int
    let start: String?
    let name: String
    let cwd: String?
    let status: String
    let cores: Double
    let rssGb: Double
    let elapsedS: Double?
    let procCount: Int?
    let finishedSteps: Int?
    let totalSteps: Int?
    let rules: [String]?
    let runningJobs: [String: [Int]]?
    let failedJobs: [String: [Int]]?
    let logFile: String?
    let logAgeS: Int?
    let progressAt: Double?
    let errorSummary: String?
    let gpuSlots: [Int]?
    let gpuMiB: Double?
    let previousProgress: Bool?
    let runID: String?

    var id: String { runID ?? "\(pid)-\(start ?? "0")" }

    func matches(_ text: String) -> Bool {
        text.isEmpty || name.localizedCaseInsensitiveContains(text) || String(pid).contains(text)
            || (rules ?? []).contains { $0.localizedCaseInsensitiveContains(text) }
            || failedJobs?.keys.contains { $0.localizedCaseInsensitiveContains(text) } == true
    }

    func steps(_ zh: Bool) -> String {
        guard let totalSteps, totalSteps > 0 else { return "—" }
        let prefix = previousProgress == true ? (zh ? "上次确认 " : "Last seen ") : ""
        return prefix + "\(finishedSteps.map(String.init) ?? "—") / \(totalSteps)" + (zh ? " 步" : " steps")
    }

    // Shorten only a log inside this working directory. Copy always uses logFile.
    var logDisplayPath: String? {
        guard let cwd, !cwd.isEmpty, let logFile else { return logFile }
        let prefix = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return logFile.hasPrefix(prefix) ? "./" + logFile.dropFirst(prefix.count) : logFile
    }

    var gpuLabel: String? {
        guard let gpuSlots, !gpuSlots.isEmpty else { return nil }
        return Fmt.gpu(gpuSlots, mib: gpuMiB)
    }

    var progressPct: Double? {
        guard let finishedSteps, finishedSteps >= 0, let totalSteps, totalSteps > 0 else { return nil }
        return min(100, 100 * Double(finishedSteps) / Double(totalSteps))
    }

    var progressLabel: String? {
        guard let pct = progressPct else { return nil }
        if pct > 0 && pct < 0.1 { return "<0.1%" }
        if pct > 99.9 && pct < 100 { return ">99.9%" }
        return Fmt.pct(pct)
    }

    var hasWarning: Bool { status == "error" || status == "stalled" }

    // Name-only reports deliberately omit a count. IDs disambiguate parallel
    // jobs of the same rule without equating a job with a workflow.
    func ruleText(failed: Bool, detail: Bool) -> String? {
        let jobs = (failed ? failedJobs : runningJobs) ?? [:]
        let names = jobs.isEmpty && !failed ? (rules ?? []) : jobs.keys.sorted()
        guard !names.isEmpty else { return nil }
        return names.map { name in
            let ids = jobs[name] ?? []
            let shared = failedJobs?[name] != nil && runningJobs?[name] != nil
            guard !ids.isEmpty, detail || shared else { return name }
            let shown = detail ? ids[...] : ids.prefix(2)
            let suffix = shown.count < ids.count ? ", …" : ""
            return name + " " + shown.map { "#\($0)" }.joined(separator: ", ") + suffix
        }.joined(separator: "  ·  ")
    }

    enum CodingKeys: String, CodingKey {
        case pid, start, name, cwd, status, cores, rules, gpuSlots, gpuMiB, previousProgress, runID
        case rssGb = "rss_gb"
        case elapsedS = "elapsed_s"
        case procCount = "proc_count"
        case finishedSteps = "finished_steps"
        case totalSteps = "total_steps"
        case runningJobs = "running_jobs"
        case failedJobs = "failed_jobs"
        case logFile = "log_file"
        case logAgeS = "log_age_s"
        case progressAt = "progress_at"
        case errorSummary = "error_summary"
    }
}

struct WorkflowSummary {
    let total, errors, stalled: Int

    init(_ workflows: [WorkflowInfo]) {
        total = workflows.count
        errors = workflows.filter { $0.status == "error" }.count
        stalled = workflows.filter { $0.status == "stalled" }.count
    }

    var hasWarning: Bool { errors + stalled > 0 }
    func activeLabel(_ zh: Bool) -> String {
        zh ? "\(total) 个活跃" : "\(total) active"
    }
    func issueLabel(_ status: String, zh: Bool) -> String {
        if status == "stalled" { return zh ? "\(stalled) 个疑似停滞" : "\(stalled) possibly stalled" }
        return zh ? "\(errors) 个有报错" : "\(errors) with errors"
    }
    func issueDescription(_ zh: Bool) -> String {
        var parts: [String] = []
        if errors > 0 { parts.append(issueLabel("error", zh: zh)) }
        if stalled > 0 { parts.append(issueLabel("stalled", zh: zh)) }
        return parts.joined(separator: " · ")
    }
    func counts(_ zh: Bool, independent: Int) -> String {
        var parts: [String] = []
        if total > 0 {
            parts.append(zh ? "\(total) 个工作流" : "\(total) \(total == 1 ? "workflow" : "workflows")")
        }
        if independent > 0 {
            let noun = independent == 1 ? "process" : "processes"
            parts.append(zh ? "\(independent) 个独立活跃进程" :
                         "\(independent) \(total > 0 ? "other " : "")active \(noun)")
        }
        return parts.joined(separator: " · ")
    }
}

// Keep rows in place while details are open. Only retain IDs, never an old snapshot.
struct RowInspection {
    private(set) var expanded: Set<String> = []
    private var order: [String] = []
    private var lastIssue: [String: String] = [:]

    func nextIssue(_ status: String, in workflows: [WorkflowInfo]) -> String? {
        let matches = rows(workflows).filter { $0.status == status }.map(\.id)
        guard !matches.isEmpty else { return nil }
        let index = matches.firstIndex { $0 == lastIssue[status] }.map { ($0 + 1) % matches.count } ?? 0
        return matches[index]
    }

    mutating func reveal(_ workflow: WorkflowInfo, in ids: [String]) {
        if workflow.hasWarning { lastIssue[workflow.status] = workflow.id }
        if !expanded.contains(workflow.id) { toggle(workflow.id, in: ids) }
    }

    mutating func toggle(_ id: String, in ids: [String]) {
        guard ids.contains(id) else { return }
        if !expanded.insert(id).inserted { expanded.remove(id) }
        refresh(ids)
    }

    mutating func reorder(_ ids: [String]) {
        if !expanded.isEmpty { order = ids }
    }

    mutating func refresh(_ ids: [String]) {
        let live = Set(ids)
        expanded.formIntersection(live)
        guard !expanded.isEmpty else { order = []; return }
        let known = Set(order)
        order = order.filter(live.contains) + ids.filter { !known.contains($0) }
    }

    func rows<Row: Identifiable>(_ current: [Row]) -> [Row] where Row.ID == String {
        guard !expanded.isEmpty else { return current }
        var live = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let kept = order.compactMap { live.removeValue(forKey: $0) }
        return kept + current.filter { live[$0.id] != nil }
    }
}

struct RecentWorkflow: Decodable, Identifiable {
    let pid: Int?
    let name: String
    let status: String
    let started: Double?
    let ended: Double?
    let lastSeen: Double?
    let finishedSteps: Int?
    let totalSteps: Int?
    let peakCores: Double?
    let peakRssGb: Double?
    let errorSummary: String?

    var id: String { "\(started ?? 0)-\(ended ?? 0)-\(pid ?? 0)" }

    func endLabel(_ zh: Bool) -> String {
        guard let ended else { return "—" }
        if let lastSeen, lastSeen <= ended {
            let sameDay = Calendar.current.isDate(Date(timeIntervalSince1970: lastSeen),
                                                   inSameDayAs: Date(timeIntervalSince1970: ended))
            return Fmt.fullStamp(lastSeen) + " – " + (sameDay ? Fmt.clock(ended) : Fmt.fullStamp(ended))
        }
        return (zh ? "发现于 " : "Observed ") + Fmt.fullStamp(ended)
    }

    enum CodingKeys: String, CodingKey {
        case pid, name, status, started, ended
        case lastSeen = "last_seen"
        case finishedSteps = "finished_steps"
        case totalSteps = "total_steps"
        case peakCores = "peak_cores"
        case peakRssGb = "peak_rss_gb"
        case errorSummary = "error_summary"
    }
}

struct ProgramUsage: Decodable, Identifiable {
    let name: String
    let count: Int
    let cores, rssGb: Double
    let gpuSlots: [Int]
    let gpuMiB: Double?
    var id: String { name }
    var label: String { count > 1 ? "\(name) × \(count)" : name }
    enum CodingKeys: String, CodingKey {
        case name, count, cores, gpuSlots, gpuMiB
        case rssGb = "rss_gb"
    }
}

struct UserUsage: Decodable, Identifiable {
    let programs: [ProgramUsage]?
    let user: String
    let isMe: Bool
    let cores: Double
    let rssGb: Double
    let activeProcs: Int
    let totalProcs: Int?
    let gpuSlots: [Int]?
    let gpuMiB: Double?

    var id: String { user }

    func matches(_ text: String) -> Bool {
        text.isEmpty || user.localizedCaseInsensitiveContains(text) ||
            programs?.contains { $0.name.localizedCaseInsensitiveContains(text) } == true
    }

    enum CodingKeys: String, CodingKey {
        case user, cores, gpuSlots, gpuMiB, programs
        case isMe = "is_me"
        case rssGb = "rss_gb"
        case activeProcs = "active_procs"
        case totalProcs = "total_procs"
    }
}

struct DiskScanEntry: Decodable, Identifiable {
    let name: String
    let gb: Double

    var id: String { name }
}

struct DiskScan: Decodable {
    let partial: Bool?
    let lastComplete: Double?
    let scannedAt: Double
    let path: String?
    let entries: [DiskScanEntry]

    var totalGb: Double? {
        partial == true ? nil : entries.first { $0.name == "~ (total)" }?.gb
    }

    enum CodingKeys: String, CodingKey {
        case path, entries, partial, lastComplete
        case scannedAt = "scanned_at"
    }
}

// Only the time axis survives alongside the numeric columns.
struct HistoryPoint {
    let ts: Double
    let interval: Int?
    let gap: Bool?
    let first, last: Double?
    let count: Int?
}

private struct HistoryRow: Decodable {
    let ts: Double
    let mineCores: Double?
    let totalUsedCores: Double?
    let memMineGb: Double?
    let memUsedGb: Double?
    let diskFreeGb: Double?
    let load1m: Double?
    struct GPU: Decodable {
        let pct, gib, mineGib, temp, watts: Double?
        enum CodingKeys: String, CodingKey {
            case pct, gib, temp, watts
            case mineGib = "mine_gib"
        }
    }
    let devices: [String: GPU]?
    let interval: Int?
    let gap: Bool?
    let first, last: Double?
    let count: Int?
    let bands: [String: [Double]]?

    enum CodingKeys: String, CodingKey {
        case ts, gap, first, last, count, bands
        case mineCores = "mine_cores"
        case totalUsedCores = "total_used_cores"
        case memMineGb = "mem_mine_gb"
        case memUsedGb = "mem_used_gb"
        case diskFreeGb = "disk_free_gb"
        case load1m = "load_1m"
        case devices, interval
    }
}

struct TrendValue {
    let mean, low, high: Double

    // Leave headroom for spikes, without turning a few idle MiB into a full plot.
    static func vramRange(peak: Double, capacity: Double?) -> ClosedRange<Double> {
        let target = max(0.25, peak * 1.08)
        let step = target <= 1 ? 0.25 : max(1, pow(2, floor(log2(target)) - 2))
        let top = ceil(target / step) * step
        guard let capacity, capacity > 0 else { return 0...top }
        return 0...min(top, ceil(max(peak, capacity)))
    }

    // Keep the mean and both endpoints in the same unit, even across 1 GiB.
    var vramReading: (amount: String, limits: String?) {
        let factor = mean < 1 ? 1024.0 : 1.0
        let limits = low == high ? nil : "[" + Fmt.trend(low * factor) + "–" + Fmt.trend(high * factor) + "]"
        return (Fmt.vram(mean), limits)
    }

    // Include both host usage and personal RSS peaks, even for archived bins.
    static func memoryRange(peak: Double) -> ClosedRange<Double> {
        let top = max(1, peak * 1.05)
        let step = pow(10.0, floor(log10(top))) / 2
        return 0...(ceil(top / step) * step)
    }

    // Disk headroom varies with the observed swing, not the size of the volume.
    static func diskRange(_ low: Double, _ high: Double) -> ClosedRange<Double> {
        let margin = max(0.5, (high - low) * 0.1)
        let bottom = max(0, floor(low - margin))
        return bottom...max(bottom + 2, ceil(high + margin))
    }
}

struct HistoryResponse: Decodable, Identifiable {
    let id = UUID()
    let cards: [String: Int]
    let start, end: Double
    let stats: [String: [Double]]
    let capacities: [String: Double]
    let points: [HistoryPoint]
    let series: [String: [TrendValue?]]

    private enum CodingKeys: String, CodingKey { case cards, start, end, stats, points, capacities, diskOnly }

    // Build the display columns on the worker's decode queue, once per response.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cards = try c.decode([String: Int].self, forKey: .cards)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        stats = try c.decode([String: [Double]].self, forKey: .stats)
        capacities = try c.decodeIfPresent([String: Double].self, forKey: .capacities) ?? [:]
        let rows = try c.decode([HistoryRow].self, forKey: .points)
        points = rows.map {
            HistoryPoint(ts: $0.ts, interval: $0.interval, gap: $0.gap, first: $0.first, last: $0.last, count: $0.count)
        }
        var columns: [String: [TrendValue?]] = [:]
        func column(_ key: String, _ read: (HistoryRow) -> Double?) {
            columns[key] = rows.map { point -> TrendValue? in
                guard let value = read(point), value.isFinite else { return nil }
                let band = point.bands?[key]
                return TrendValue(mean: value, low: band?.first ?? value, high: band?.last ?? value)
            }
        }
        column("disk_free_gb", { $0.diskFreeGb })
        if try c.decodeIfPresent(Bool.self, forKey: .diskOnly) == true {
            series = columns
            return
        }
        column("mine_cores", { $0.mineCores })
        column("total_used_cores", { $0.totalUsedCores })
        column("mem_mine_gb", { $0.memMineGb })
        column("mem_used_gb", { $0.memUsedGb })
        column("load_1m", { $0.load1m })
        for uid in cards.keys {
            column(uid + "_pct", { $0.devices?[uid]?.pct })
            column(uid + "_gib", { $0.devices?[uid]?.gib })
            column(uid + "_mine_gib", { $0.devices?[uid]?.mineGib })
            column(uid + "_temp", { $0.devices?[uid]?.temp })
            column(uid + "_watts", { $0.devices?[uid]?.watts })
        }
        series = columns
    }

    var deviceIDs: [String] {
        cards.keys.sorted { (cards[$0]!, $0) < (cards[$1]!, $1) }
    }

    func latest(_ key: String) -> Double? { (series[key]?.last ?? nil)?.mean }

    // The worker splits bins where a metric becomes unavailable.
    func coverage(_ key: String) -> (valid: Int, total: Int) {
        guard let values = series[key] else { return (0, 0) }
        var valid = 0, total = 0
        for (point, value) in zip(points, values) {
            let count = point.count ?? 1
            total += count
            if value != nil { valid += count }
        }
        return (valid, total)
    }

    // Preserve the chosen slots. Missing devices can return on another date range.
    func comparison(preferred: [String], live: [GPUMetrics] = []) -> [String] {
        let ids = deviceIDs
        if ids.count <= 2 && preferred.isEmpty { return ids }
        func priority(_ id: String) -> (Int, Double, Int, String) {
            let device = live.first { $0.uuid == id }
            let mine = device == nil ? latest(id + "_mine_gib") : device?.mineMib
            let load = (device == nil ? latest(id + "_pct") : device?.utilPct) ?? 0
            let active = load > 0 || device?.owners?.isEmpty == false
            return ((mine ?? 0) > 0 ? 0 : (active ? 1 : 2), -load, cards[id]!, id)
        }
        var remaining = ids.filter { !preferred.contains($0) }.sorted { priority($0) < priority($1) }
        return (0..<2).compactMap { i in
            if preferred.indices.contains(i), cards[preferred[i]] != nil { return preferred[i] }
            return remaining.isEmpty ? nil : remaining.removeFirst()
        }
    }

    func index(at time: Double) -> Int? {
        guard time >= start, time <= end, !points.isEmpty else { return nil }
        var lower = 0, upper = points.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if points[mid].ts < time { lower = mid + 1 } else { upper = mid }
        }
        let left = max(0, lower - 1), right = min(points.count - 1, lower)
        func distance(_ p: HistoryPoint) -> Double {
            max(0, (p.first ?? p.ts) - time, time - (p.last ?? p.ts))
        }
        let best = distance(points[left]) < distance(points[right]) ? left : right
        return distance(points[best]) <= 1.1 * Double(points[best].interval ?? 60) ? best : nil
    }
}

struct WorkflowPage: Decodable {
    let status: String
    let page, limit, total: Int
    let rows: [RecentWorkflow]
    var pageCount: Int { max(1, (total + limit - 1) / limit) }
}

struct ArchivePolicy: Codable, Equatable {
    enum Mode: String, Codable { case original, compact5, compact15, rolling }
    var mode: Mode = .original
    var days = 7

    // Keep presentation choices separate from the persisted worker protocol.
    struct Draft {
        enum Choice { case all, summarize, delete }
        var choice: Choice
        var days: Int
        var minutes: Int

        init(_ saved: ArchivePolicy = ArchivePolicy()) {
            switch saved.mode {
            case .original: choice = .all
            case .compact5, .compact15: choice = .summarize
            case .rolling: choice = .delete
            }
            days = saved.days
            minutes = saved.mode == .compact15 ? 15 : 5
        }

        func policy(from saved: ArchivePolicy) -> ArchivePolicy {
            switch choice {
            case .all: return ArchivePolicy(days: saved.days)
            case .summarize: return ArchivePolicy(mode: minutes == 15 ? .compact15 : .compact5, days: days)
            case .delete: return ArchivePolicy(mode: .rolling, days: days)
            }
        }
    }
}

struct ArchiveInfo: Decodable {
    let first, last: Double?
    let samples, bins, tasks, size: Int
    let fileBytes, reusable, conflicts, overlaps: Int?
}

struct ArchiveOperation: Encodable {
    let kind: String
    var dataset: String?
    var start, end: Double?
    var path: String?
}

struct HistoryRequest: Encodable {
    let kind: String
    var id = UUID()
    var hours, pixels, page: Int?
    var start, end: Double?
    var status: String?
    var query: String?
    var targets: [OutcomeTarget]?
    var runs: [String]?
    var diskOnly: Bool?

    var isFirstWorkflowPage: Bool {
        kind == "tasks" && page == 0 && status == "all" && (query ?? "").isEmpty &&
            start == nil && end == nil && targets == nil && runs == nil
    }
}

struct OutcomeTarget: Codable, Equatable {
    let pid: Int
    let time: Double
}

// MARK: - App Navigation & Preferences

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview
    case workflows
    case trends
    case users
    case storage

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .workflows: return "point.3.connected.trianglepath.dotted"
        case .trends: return "chart.xyaxis.line"
        case .users: return "person.2"
        case .storage: return "internaldrive"
        }
    }

    func title(zh: Bool) -> String {
        switch self {
        case .overview: return zh ? "资源概览" : "Overview"
        case .workflows: return zh ? "任务" : "Tasks"
        case .trends: return zh ? "历史趋势" : "Trends"
        case .users: return zh ? "多用户" : "Users"
        case .storage: return zh ? "存储分析" : "Storage"
        }
    }
}

enum HistoryRange: Int, CaseIterable, Identifiable {
    case hours6 = 6
    case hours24 = 24
    case days3 = 72
    case days7 = 168
    case days30 = 720
    case days90 = 2160

    var id: Int { rawValue }

    func label(zh: Bool) -> String {
        switch self {
        case .hours6: return zh ? "6 小时" : "6h"
        case .hours24: return zh ? "24 小时" : "24h"
        case .days3: return zh ? "3 天" : "3d"
        case .days7: return zh ? "7 天" : "7d"
        case .days30: return zh ? "30 天" : "30d"
        case .days90: return zh ? "90 天" : "90d"
        }
    }
}

enum TrendWindow: Hashable {
    case storageWeek
    case preset(HistoryRange)
    case dates(Date, Date) // Local calendar days, exclusive upper bound.

    var calendarRange: CalendarRange? {
        guard case let .dates(start, end) = self else { return nil }
        return CalendarRange(first: start, last: end.addingTimeInterval(-1))
    }

    func request(pixels: Int) -> HistoryRequest {
        switch self {
        case .storageWeek: return HistoryRequest(kind: "trends", hours: 168, pixels: pixels, diskOnly: true)
        case .preset(let range): return HistoryRequest(kind: "trends", hours: range.rawValue, pixels: pixels)
        case let .dates(from, until):
            return HistoryRequest(kind: "trends", hours: 0, pixels: pixels,
                                  start: from.timeIntervalSince1970, end: until.timeIntervalSince1970)
        }
    }
}

struct CalendarRange: Equatable {
    var first: Date
    var last: Date
    var start: Date { Calendar.current.startOfDay(for: first) }
    var end: Date { Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: last))! }
    var valid: Bool { start < end }
    var label: String {
        let from = Fmt.archiveDay(first), to = Fmt.archiveDay(last)
        return from == to ? from : from + " – " + to
    }
}

enum UserSortColumn {
    case active
    case cores
    case rss
    case user
    case gpu
}

// MARK: - Formatting Helpers

enum Fmt {
    static func gpu(_ slots: [Int], mib: Double?) -> String {
        guard !slots.isEmpty else { return "—" }
        return "GPU " + slots.map(String.init).joined(separator: ", ") + " · " + Fmt.mib(mib)
    }

    static func cpuUsage(_ value: Double, zh: Bool) -> String {
        let amount = cores(value)
        return amount + (zh ? " 核" : (amount == "1" ? " core" : " cores"))
    }

    static func rss(_ gigabytes: Double?) -> String {
        guard let gb = gigabytes, gb.isFinite, gb >= 0 else { return "—" }
        if gb >= 1 { return gib(gb) }
        if gb > 0 && gb * 1024 < 1 { return "<1 MiB" }
        return mib(gb * 1024)
    }

    static func cores(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.001 {
            return String(format: "%.0f", rounded)
        }
        return String(format: "%.1f", rounded)
    }

    static func trend(_ value: Double) -> String {
        if value > 0 && value < 0.001 { return "<0.001" }
        return value > 0 && value < 0.1 ? String(format: "%.3f", value) : cores(value)
    }

    static func vram(_ gib: Double) -> String {
        gib < 1 ? trend(gib * 1024) + " MiB" : trend(gib) + " GiB"
    }

    static func pct(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.001 {
            return String(format: "%.0f%%", rounded)
        }
        return String(format: "%.1f%%", rounded)
    }

    static func gib(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        if value >= 1024 {
            return String(format: "%.1f TiB", value / 1024.0)
        }
        if value >= 100 {
            return String(format: "%.0f GiB", value)
        }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.001 {
            return String(format: "%.0f GiB", rounded)
        }
        return String(format: "%.1f GiB", rounded)
    }

    static func mib(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        if value < 1024 {
            return String(format: "%.0f MiB", value)
        }
        return gib(value / 1024.0)
    }

    static func deltaGib(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let sign = value > 0 ? "+" : value < 0 ? "−" : ""
        let absVal = abs(value)
        if absVal >= 1024 {
            return "\(sign)\(String(format: "%.1f TiB", absVal / 1024.0))"
        }
        return "\(sign)\(cores(absVal)) GiB"
    }

    static func duration(_ seconds: Double?, zh: Bool, compact: Bool = false) -> String {
        guard let seconds, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let s = Int(seconds)
        let d = s / 86400
        let h = (s % 86400) / 3600
        let m = (s % 3600) / 60
        if zh {
            if compact {
                if d > 0 { return "\(d)天\(h)时" }
                if h > 0 { return "\(h)时\(m)分" }
                return m > 0 ? "\(m)分" : "\(s)秒"
            }
            if d > 0 { return "\(d) 天 \(h) 小时" }
            if h > 0 { return "\(h) 小时 \(m) 分" }
            return m > 0 ? "\(m) 分" : "\(s) 秒"
        } else {
            if d > 0 { return "\(d)d \(h)h" }
            if h > 0 { return "\(h)h \(m)m" }
            if m > 0 { return "\(m)m" }
            return "\(s)s"
        }
    }

    static func ago(_ seconds: Double?, zh: Bool) -> String {
        guard let seconds, seconds.isFinite else { return "—" }
        let s = max(0, Int(seconds))
        if s < 5 { return zh ? "刚刚" : "just now" }
        if s < 60 { return zh ? "\(s) 秒前" : "\(s)s ago" }
        if s < 3600 { return zh ? "\(s / 60) 分钟前" : "\(s / 60)m ago" }
        return zh ? "\(s / 3600) 小时前" : "\(s / 3600)h ago"
    }

    private static let clockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private static let shortClockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let stampFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm:ss"
        return df
    }()

    private static let archiveFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yy/MM/dd HH:mm"
        return df
    }()

    static func archiveDay(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "en_CA")))
    }

    static func clock(_ ts: Double?) -> String {
        guard let ts, ts > 0 else { return "—" }
        return clockFormatter.string(from: Date(timeIntervalSince1970: ts))
    }

    static func shortClock(_ date: Date) -> String {
        shortClockFormatter.string(from: date)
    }

    static func stamp(_ ts: Double?) -> String {
        guard let ts, ts > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: ts)
        if Calendar.current.isDateInToday(date) {
            return clockFormatter.string(from: date)
        }
        return fullStamp(ts)
    }

    static func fullStamp(_ ts: Double?) -> String {
        guard let ts, ts > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: ts)
        if !Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return archiveFormatter.string(from: date)
        }
        return stampFormatter.string(from: date)
    }
}

struct ServerProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var host = ""
    var login = ""
    var port = ""
    var key = ""
    var user = ""
    var home = ""
    var mount = ""
    var threshold = 0
    var archive = ArchivePolicy()

    var title: String { name.isEmpty ? host : name }
    var scope: [String] { [host.lowercased(), port, login, user, mount, home] }
    func sameWorker(as other: ServerProfile) -> Bool {
        var copy = self
        copy.name = other.name
        return copy == other
    }
    var valid: Bool {
        let parts = home.split(separator: "/")
        return host.wholeMatch(of: #/[A-Za-z0-9_:][A-Za-z0-9_.:\-]*/#) != nil &&
        (port.isEmpty || (1...65535).contains(Int(port) ?? 0)) &&
        [login,user].allSatisfy { $0.isEmpty || $0.wholeMatch(of: #/[A-Za-z0-9_][a-zA-Z0-9_.@\-]*/#) != nil } &&
        [key,home,mount].allSatisfy { $0.isEmpty || ($0.hasPrefix("/") && $0.rangeOfCharacter(from: .controlCharacters) == nil) } &&
        threshold >= 0 && (home.isEmpty || (!parts.contains("..") && parts.contains { $0 != "." }))
    }
    static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    var verifyCommand: String {
        var args = ["ssh", "-o", "StrictHostKeyChecking=ask", "-S", "none"]
        if !port.isEmpty { args += ["-p", port] }
        if !login.isEmpty { args += ["-l", Self.quoted(login)] }
        if !key.isEmpty { args += ["-i", Self.quoted(key)] }
        return (args + ["--", Self.quoted(host)]).joined(separator: " ")
    }

    func terminalCommand(for error: String?) -> String? {
        guard valid else { return nil }
        switch error {
        case "unknownHost": return verifyCommand
        case "keyPermissions" where !key.isEmpty: return "chmod 600 " + Self.quoted(key)
        case "key" where !key.isEmpty: return "ssh-add --apple-use-keychain " + Self.quoted(key)
        default: return nil
        }
    }

    static func aliases(in text: String) -> [String] {
        var names = Set<String>()
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(maxSplits: 1) { $0.isWhitespace || $0 == "=" }
            guard parts.count == 2, parts[0].lowercased() == "host" else { continue }
            var tokens = [String](), token = ""
            var quoted = false
            for ch in parts[1] {
                if ch == "#" && !quoted { break }
                if ch == "\"" { quoted.toggle() }
                else if !quoted && (ch.isWhitespace || ch == "=") {
                    if !token.isEmpty { tokens.append(token); token = "" }
                } else { token.append(ch) }
            }
            guard !quoted else { continue }
            for host in tokens + [token] where ServerProfile(host: host).valid { names.insert(host) }
        }
        return names.sorted()
    }
}

struct Monitoring: Codable, Equatable {
    var interval = 60
    var scan = 7200
}

struct Preferences: Codable, Equatable {
    var profiles: [ServerProfile] = []
    var selected: UUID?
    var language = "system"
    var appearance = "system"
    var landing = "last"
    var menu = true
    var compactMenu = false
    var monitoring = Monitoring()
    var notify = true
    var events: Set<String> = ["completed", "failed", "online", "offline", "disk"]
    var cooldown = 600
    var active: ServerProfile? { profiles.first { $0.id == selected } }

    mutating func saveProfile(_ draft: ServerProfile, asNew: Bool = false) -> ServerProfile {
        var item = draft
        if let index = profiles.firstIndex(where: { $0.id == item.id }) {
            if !asNew && profiles[index].scope == item.scope {
                item.archive = profiles[index].archive
                profiles[index] = item
                return item
            }
            item.id = UUID()
            item.archive = ArchivePolicy()
            var n = 2
            while profiles.contains(where: { $0.title == item.title }) {
                item.name = draft.title + " (\(n))"
                n += 1
            }
        }
        if profiles.isEmpty { selected = item.id }
        profiles.append(item)
        return item
    }

    mutating func removeProfile(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        if selected == id { selected = nil }
    }

    func write(to file: URL) throws {
        let data = try JSONEncoder().encode(self)
        let tmp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard rename(tmp.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

// One pending minute for the active profile. Retain a task label only for a single result.
struct CompletionBatch {
    let profileID: UUID
    let title: String
    let deadline: Date
    private(set) var count = 1
    private var detail: String
    private(set) var outcomes: [OutcomeTarget] = []

    init(profile: ServerProfile, detail: String, now: Date, outcome: OutcomeTarget? = nil) {
        profileID = profile.id
        title = profile.title
        deadline = Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / 60) + 1) * 60)
        self.detail = detail
        if let outcome { outcomes = [outcome] }
    }

    mutating func append(profile: UUID, now: Date, outcome: OutcomeTarget? = nil) -> Bool {
        guard profileID == profile, now < deadline, deadline.timeIntervalSince(now) <= 60 else { return false }
        count += 1
        if let outcome { outcomes.append(outcome) }
        detail = ""
        return true
    }

    func body(_ zh: Bool) -> String {
        if count > 1 { return zh ? "\(count) 个工作流已完成" : "\(count) workflows completed" }
        let label = zh ? "工作流完成" : "Workflow completed"
        return detail.isEmpty ? label : "\(label) · \(detail)"
    }
}

struct NoticeRoute: Codable {
    let profile: UUID
    let event: String
    var runs: [String] = []
    var outcomes: [OutcomeTarget] = []
}

struct WorkerMessage: Decodable {
    let state: MonitorState?
    let history: HistoryResponse?
    let requestID: UUID?
    let workflows: WorkflowPage?
    let lastCompleted: RecentWorkflow?
    let processes: [LiveProcess]?
    let processError: Bool?
    let runs: [String]?
    let outcome: OutcomeTarget?
    let archive: ArchiveInfo?
    let exported: Int?
    let fatal, historyError, event, detail, key, diagnostic: String?
    let sampled, scanned: Bool?
}

extension MonitorState {
    func issue(_ zh: Bool) -> String? {
        guard let error else { return nil }
        switch errorKind {
        case "unknownHost": return zh ? "尚未信任主机。请在终端核对指纹。" : "Untrusted host. Verify the fingerprint in Terminal."
        case "changed": return zh ? "主机密钥已更改或撤销，已停止连接。请联系管理员。" : "Host key changed or revoked. Connection stopped. Contact the administrator."
        case "identity": return zh ? "主机、用户或挂载点已变更。请另存配置。" : "Host, user or volume changed. Save a new profile."
        case "keyPermissions": return zh ? "私钥权限过宽。请核对文件并将权限设为 600。" : "Private key permissions are too open. Check the file and set its mode to 600."
        case "key": return zh ? "密钥认证失败。请检查账号，加密私钥需先用 ssh-add 解锁。" : "Key rejected. Check the login and unlock protected keys with ssh-add."
        case "auth": return zh ? "请检查 SSH 账号和密钥。加密私钥需先用 ssh-add 加入代理。" : "Check your SSH login and key. Load protected keys into the agent with ssh-add."
        case "dns": return zh ? "无法解析主机名，请检查 SSH 别名或网络。" : "Cannot resolve host. Check the SSH alias or network."
        case "refused": return zh ? "连接被拒绝，请检查 SSH 端口。" : "Connection refused. Check the SSH port."
        case "timeout": return zh ? "采样超时" : "Probe timed out"
        case "database": return zh ? "无法读写本地历史记录" : "Cannot access local history"
        default: return error
        }
    }
}

func gpuIssue(_ status: String?, _ zh: Bool) -> String? {
    switch status {
    case "driver": return zh ? "GPU 驱动或工具不可用" : "GPU driver or utility unavailable"
    case "timeout": return zh ? "GPU 采样超时" : "GPU sampling timed out"
    case "unsupported": return zh ? "缺少 timeout，已跳过 GPU 采样" : "GPU sampling requires timeout"
    default: return nil
    }
}
