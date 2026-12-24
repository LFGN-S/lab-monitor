import Foundation

// MARK: - API Response Models

struct IdentityResponse: Decodable {
    let app: String
    let pid: Int
    let root: String
    let demo: Bool
}

struct OptionsPayload: Decodable {
    let menu: Bool?
    let notify: Bool?
    let lang: String?
}

struct MonitorState: Decodable {
    let ok: Bool
    let platform: String?
    let stale: Bool
    let received: Double?
    let home: String?
    let recent: [RecentWorkflow]?
    let options: OptionsPayload?
    let menuFailed: Bool?
    let diskError: String?
    let error: String?
    let demo: Bool
    let sshHost: String?
    let intervalS: Int?
    let probeMs: Int?
    let snapshot: Snapshot?
    let diskScan: DiskScan?
    let diskScanning: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, platform, stale, received, home, recent, options, error, demo, snapshot
        case menuFailed = "menu_failed"
        case diskError = "disk_error"
        case sshHost = "ssh_host"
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
    let gpus: [GPUMetrics]?
    let workflows: [WorkflowInfo]?
    let otherMyProcs: [ProcessRow]?
    let users: [UserUsage]?

    enum CodingKeys: String, CodingKey {
        case timestamp, hostname, user, cpu, memory, disk, gpus, workflows, users
        case uptimeS = "uptime_s"
        case loadAvg = "load_avg"
        case otherMyProcs = "other_my_procs"
    }
}

struct CPUMetrics: Decodable {
    let totalCores: Int
    let mineCores: Double
    let othersCores: Double
    let idleCores: Double
    let estimated: Bool?
    let busyPct: Double?
    let iowaitPct: Double?

    var usedCores: Double { mineCores + othersCores }
    var effectiveBusyPct: Double {
        if let busyPct { return busyPct }
        guard totalCores > 0 else { return 0 }
        return (usedCores / Double(totalCores)) * 100.0
    }

    enum CodingKeys: String, CodingKey {
        case totalCores = "total_cores"
        case mineCores = "mine_cores"
        case othersCores = "others_cores"
        case idleCores = "idle_cores"
        case estimated
        case busyPct = "busy_pct"
        case iowaitPct = "iowait_pct"
    }
}

struct MemoryMetrics: Decodable {
    let totalGb: Double
    let mineGb: Double
    let othersGb: Double?
    let freeGb: Double
    let usedGb: Double?
    let swapTotal: Double?
    let swapUsed: Double?

    var effectiveUsedGb: Double {
        usedGb ?? max(0, totalGb - freeGb)
    }

    var usedPct: Double {
        guard totalGb > 0 else { return 0 }
        return (effectiveUsedGb / totalGb) * 100.0
    }

    enum CodingKeys: String, CodingKey {
        case totalGb = "total_gb"
        case mineGb = "mine_gb"
        case othersGb = "others_gb"
        case freeGb = "free_gb"
        case usedGb = "used_gb"
        case swapTotal = "swap_total"
        case swapUsed = "swap_used"
    }
}

struct DiskMetrics: Decodable {
    let mount: String
    let totalGb: Double
    let usedGb: Double
    let freeGb: Double
    let usedPct: Double
    let freePct: Double
    let alert: Bool
    let changes: [String: Double?]?

    enum CodingKeys: String, CodingKey {
        case mount, alert, changes
        case totalGb = "total_gb"
        case usedGb = "used_gb"
        case freeGb = "free_gb"
        case usedPct = "used_pct"
        case freePct = "free_pct"
    }
}

struct GPUProcess: Decodable, Identifiable {
    let pid: Int
    let user: String?
    let isMe: Bool?
    let command: String?
    let usedMib: Double?

    var id: String { "\(pid)-\(command ?? "")" }

    enum CodingKeys: String, CodingKey {
        case pid, user, command
        case isMe = "is_me"
        case usedMib = "used_mib"
    }
}

struct GPUMetrics: Decodable, Identifiable {
    let index: Int
    let name: String
    let utilPct: Double?
    let usedMib: Double?
    let totalMib: Double?
    let tempC: Double?
    let watts: Double?
    let limitW: Double?
    let processes: [GPUProcess]?

    var id: Int { index }

    var shortName: String {
        name.replacingOccurrences(of: "NVIDIA ", with: "")
    }

    var vramPct: Double {
        guard let usedMib, let totalMib, totalMib > 0 else { return 0 }
        return min(100, (usedMib / totalMib) * 100.0)
    }

    enum CodingKeys: String, CodingKey {
        case index, name, processes, watts
        case utilPct = "util_pct"
        case usedMib = "used_mib"
        case totalMib = "total_mib"
        case tempC = "temp_c"
        case limitW = "limit_w"
    }
}

struct ProcessRow: Decodable, Identifiable {
    let pid: Int
    let cores: Double
    let rssGb: Double
    let etimes: Int
    let shortCmd: String?
    let args: String

    var id: Int { pid }

    var displayShortCmd: String {
        if let shortCmd, !shortCmd.isEmpty { return shortCmd }
        return args
    }

    enum CodingKeys: String, CodingKey {
        case pid, cores, etimes, args
        case rssGb = "rss_gb"
        case shortCmd = "short_cmd"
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
    let elapsedS: Double
    let procCount: Int?
    let finishedSteps: Int?
    let totalSteps: Int?
    let progressPct: Double?
    let rules: [String]?
    let latestRule: String?
    let logFile: String?
    let logAgeS: Int?
    let progressAt: Double?
    let errorSummary: String?
    let children: [ProcessRow]?

    var id: String { "\(pid)-\(start ?? "0")" }

    var hasProgress: Bool {
        if let finishedSteps, let totalSteps, totalSteps > 0 {
            return finishedSteps >= 0
        }
        return false
    }

    var effectiveProgressPct: Double {
        if let progressPct { return min(100, max(0, progressPct)) }
        if let finishedSteps, let totalSteps, totalSteps > 0 {
            return min(100, max(0, (Double(finishedSteps) / Double(totalSteps)) * 100.0))
        }
        return 0
    }

    var activeRulesText: String? {
        if let rules, !rules.isEmpty {
            return rules.joined(separator: ", ")
        }
        if let latestRule, !latestRule.isEmpty {
            return latestRule
        }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case pid, start, name, cwd, status, cores, rules, children
        case rssGb = "rss_gb"
        case elapsedS = "elapsed_s"
        case procCount = "proc_count"
        case finishedSteps = "finished_steps"
        case totalSteps = "total_steps"
        case progressPct = "progress_pct"
        case latestRule = "latest_rule"
        case logFile = "log_file"
        case logAgeS = "log_age_s"
        case progressAt = "progress_at"
        case errorSummary = "error_summary"
    }
}

struct RecentWorkflow: Decodable, Identifiable {
    let pid: Int?
    let name: String
    let status: String
    let started: Double?
    let ended: Double?
    let finishedSteps: Int?
    let totalSteps: Int?
    let peakCores: Double?
    let peakRssGb: Double?
    let errorSummary: String?

    var id: String { "\(name)-\(ended ?? 0)-\(pid ?? 0)" }

    enum CodingKeys: String, CodingKey {
        case pid, name, status, started, ended
        case finishedSteps = "finished_steps"
        case totalSteps = "total_steps"
        case peakCores = "peak_cores"
        case peakRssGb = "peak_rss_gb"
        case errorSummary = "error_summary"
    }
}

struct UserUsage: Decodable, Identifiable {
    let user: String
    let isMe: Bool
    let cores: Double
    let rssGb: Double
    let activeProcs: Int
    let totalProcs: Int?
    let topCmd: String

    var id: String { user }

    enum CodingKeys: String, CodingKey {
        case user, cores
        case isMe = "is_me"
        case rssGb = "rss_gb"
        case activeProcs = "active_procs"
        case totalProcs = "total_procs"
        case topCmd = "top_cmd"
    }
}

struct DiskScanEntry: Decodable, Identifiable {
    let name: String
    let gb: Double

    var id: String { name }
}

struct DiskScan: Decodable {
    let ok: Bool?
    let scannedAt: Double
    let path: String?
    let entries: [DiskScanEntry]

    enum CodingKeys: String, CodingKey {
        case ok, path, entries
        case scannedAt = "scanned_at"
    }
}

struct HistoryPoint: Decodable, Identifiable {
    let ts: Double
    let totalCores: Int?
    let mineCores: Double?
    let othersCores: Double?
    let totalUsedCores: Double?
    let memTotalGb: Double?
    let memMineGb: Double?
    let memUsedGb: Double?
    let diskFreeGb: Double?
    let load1m: Double?
    let gpu0Pct: Double?
    let gpu1Pct: Double?
    let gpu0Gib: Double?
    let gpu1Gib: Double?
    let gap: Bool?

    var id: Double { ts }
    var date: Date { Date(timeIntervalSince1970: ts) }

    enum CodingKeys: String, CodingKey {
        case ts, gap
        case totalCores = "total_cores"
        case mineCores = "mine_cores"
        case othersCores = "others_cores"
        case totalUsedCores = "total_used_cores"
        case memTotalGb = "mem_total_gb"
        case memMineGb = "mem_mine_gb"
        case memUsedGb = "mem_used_gb"
        case diskFreeGb = "disk_free_gb"
        case load1m = "load_1m"
        case gpu0Pct = "gpu0_pct"
        case gpu1Pct = "gpu1_pct"
        case gpu0Gib = "gpu0_gib"
        case gpu1Gib = "gpu1_gib"
    }
}

struct HistoryResponse: Decodable {
    let hours: Double
    let stats: [String: [Double]]?
    let points: [HistoryPoint]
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
        case .workflows: return zh ? "任务流" : "Workflows"
        case .trends: return zh ? "历史趋势" : "Trends"
        case .users: return zh ? "多用户" : "Users"
        case .storage: return zh ? "存储分析" : "Storage"
        }
    }
}

enum HistoryRange: Int, CaseIterable, Identifiable {
    case hours6 = 6
    case hours24 = 24
    case days7 = 168

    var id: Int { rawValue }

    func label(zh: Bool) -> String {
        switch self {
        case .hours6: return zh ? "6 小时" : "6h"
        case .hours24: return zh ? "24 小时" : "24h"
        case .days7: return zh ? "7 天" : "7d"
        }
    }
}

enum UserSortColumn: String, CaseIterable {
    case cores
    case rss
    case active
    case user
}

// MARK: - Formatting Helpers

enum Fmt {
    static func cores(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.001 {
            return String(format: "%.0f", rounded)
        }
        return String(format: "%.1f", rounded)
    }

    static func pct(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.001 {
            return String(format: "%.0f%%", rounded)
        }
        return String(format: "%.1f%%", rounded)
    }

    static func gib(_ value: Double?, compactSmall: Bool = false) -> String {
        guard let value, value.isFinite else { return "—" }
        if compactSmall && value < 0.1 {
            return value == 0 ? "<0.01 GiB" : String(format: "%.2f GiB", value)
        }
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

    static func duration(_ seconds: Double, zh: Bool, compact: Bool = false) -> String {
        let s = max(0, Int(seconds))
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
        return stampFormatter.string(from: date)
    }

    static func fullStamp(_ ts: Double?) -> String {
        guard let ts, ts > 0 else { return "—" }
        return stampFormatter.string(from: Date(timeIntervalSince1970: ts))
    }
}
