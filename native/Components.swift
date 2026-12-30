import SwiftUI
import AppKit

// MARK: - LFGN Adaptive Theme (Light & Dark)

enum LFGN {
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        })
    }

    static let sidebar = dynamic(light: 0xEFEEEA, dark: 0x202122)
    static let selection = dynamic(light: 0xE5E0D6, dark: 0x40392F)
    static let paper       = dynamic(light: 0xF7F7F5, dark: 0x191A1B)
    static let surface     = dynamic(light: 0xFFFFFF, dark: 0x232425)
    static let surfaceSub  = dynamic(light: 0xFBFBF9, dark: 0x202122)
    static let ink         = dynamic(light: 0x161616, dark: 0xF4F2EB)
    static let secondary   = dynamic(light: 0x434440, dark: 0xD6D3CC)
    static let label       = dynamic(light: 0x60615C, dark: 0xBBBCB6)
    static let muted       = dynamic(light: 0x6B6B66, dark: 0xAFAEA7)
    static let line        = dynamic(light: 0xE1E1DD, dark: 0x3D3F41)
    static let controlLine = dynamic(light: 0x8C8C87, dark: 0x91938F)
    static let gold        = dynamic(light: 0xA8834E, dark: 0xD7AF74)
    static let series      = dynamic(light: 0xA07437, dark: 0xE1AF67)
    static let gpuBlue     = dynamic(light: 0x2B5F93, dark: 0x83BFFC)
    static let gpuViolet   = dynamic(light: 0x8757AA, dark: 0xD6A4F4)
    static func gpu(_ slot: Int) -> Color {
        switch slot % 4 {
        case 0: return gpuBlue
        case 1: return gpuViolet
        case 2: return dynamic(light: 0x187670, dark: 0x6ED8CE)
        default: return dynamic(light: 0x5656AF, dark: 0xB6B5FF)
        }
    }
    static let online      = dynamic(light: 0x327458, dark: 0x83C7A2)
    static let warning     = dynamic(light: 0x9A5808, dark: 0xF4B961)
    static let danger      = dynamic(light: 0x9C4335, dark: 0xFF9985)
}

// MARK: - Native Card (LFGN Paper + Crisp Hairline)

struct NativeCard<Content: View>: View {
    var accentBorder: Color? = nil
    var leftAccent: Color? = nil
    var padding: CGFloat = 15
    var fillHeight: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LFGN.surface)
            )
            .overlay(alignment: .leading) {
                if let leftAccent {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 8,
                        bottomLeadingRadius: 8,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 0
                    )
                    .fill(leftAccent)
                    .frame(width: 2.5)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        accentBorder ?? LFGN.line,
                        lineWidth: accentBorder == nil ? 0.75 : 1.0
                    )
            )
    }
}

// MARK: - Quiet Status Indicator (Dot + Text, no loud pill fill)

struct StatusIndicator: View {
    let text: String
    let color: Color
    var prominent: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 12).weight(prominent ? .semibold : .medium))
                .foregroundStyle(prominent ? color : LFGN.secondary)
                .lineLimit(1)
        }
    }
}

struct QuietBadge: View {
    let text: String
    var color: Color = LFGN.secondary
    var tinted: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 12).monospacedDigit().weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tinted ? color.opacity(0.10) : LFGN.paper)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(tinted ? color.opacity(0.28) : LFGN.line, lineWidth: 0.75)
            )
    }
}

// MARK: - Segmented Resource Bar

struct BarSegment {
    let fraction: Double
    let color: Color
}

struct SegmentedResourceBar: View {
    let segments: [BarSegment]
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(0, geo.size.width)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                    .fill(LFGN.line)
                HStack(spacing: 1) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                        let clamped = max(0, min(1, seg.fraction))
                        if clamped > 0.002 {
                            Rectangle()
                                .fill(seg.color)
                                .frame(width: max(2, totalWidth * clamped))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
            }
        }
        .frame(height: height)
    }
}

// MARK: - Gap-aware Sparkline

struct MiniSparkline: View {
    let points: [HistoryPoint]
    let extractor: (HistoryPoint) -> Double?
    let end: Double
    let capacity: Double?
    let threshold: Double?

    var body: some View {
        Canvas { ctx, size in
            let start = end - 6 * 3600
            let rows = points.filter { $0.ts >= start && $0.ts <= end }
            let values = rows.compactMap(extractor).filter(\.isFinite)
            guard let high = values.max(), let low = values.min() else { return }
            let range = capacity.map { 0...max(1, $0, high) } ?? TrendValue.diskRange(low, high)
            let color = capacity == nil ? LFGN.ink : LFGN.series
            func y(_ value: Double) -> CGFloat {
                1 + (size.height-2) * (range.upperBound-value) / (range.upperBound-range.lowerBound)
            }
            var line = Path(), fill = Path(), previous: CGFloat?
            func finish() {
                guard let x = previous else { return }
                fill.addLine(to: CGPoint(x: x, y: size.height))
                fill.closeSubpath()
                previous = nil
            }
            for row in rows {
                if row.gap == true { finish() }
                guard let value = extractor(row), value.isFinite else { finish(); continue }
                let p = CGPoint(x: (row.ts-start)/(end-start) * (size.width-2)+1, y: y(value))
                if previous == nil {
                    line.move(to: p)
                    fill.move(to: CGPoint(x: p.x, y: size.height))
                }
                line.addLine(to: p)
                fill.addLine(to: p)
                previous = p.x
            }
            finish()
            ctx.fill(fill, with: .color(color.opacity(0.08)))
            let stroke = StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
            ctx.stroke(line, with: .color(color), style: stroke)
            if let threshold, low < threshold {
                let top = max(0, y(threshold))
                ctx.clip(to: Path(CGRect(x: 0, y: top, width: size.width, height: size.height-top)))
                ctx.stroke(line, with: .color(LFGN.danger), style: stroke)
            }
        }
        .frame(height: 30)
    }
}

// MARK: - Section Title Header (Restrained Serif Accent + Crisp Mono Count)

struct WorkflowHeading: View {
    let summary: WorkflowSummary
    let zh: Bool
    let onIssue: (String) -> Void

    private func issueButton(_ status: String) -> some View {
        let stalled = status == "stalled"
        let hint = stalled ? (zh ? "定位疑似停滞的工作流" : "Show a possibly stalled workflow")
                           : (zh ? "定位有报错的工作流" : "Show a workflow with errors")
        return Button { onIssue(status) } label: {
            HStack(spacing: 5) {
                Image(systemName: stalled ? "clock" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                Text(summary.issueLabel(status, zh: zh))
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .foregroundStyle(LFGN.warning)
            .padding(.horizontal, 8).frame(height: 24)
            .background(LFGN.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).fixedSize().help(hint).accessibilityHint(hint)
    }

    var body: some View {
        let heading = HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(zh ? "Snakemake 任务" : "Snakemake Workflows")
                .font(.system(size: 18, design: .serif)).foregroundStyle(LFGN.ink)
            Text(summary.activeLabel(zh))
                .font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.label)
        }.fixedSize()
        let issues = HStack(spacing: 8) {
            if summary.errors > 0 { issueButton("error") }
            if summary.stalled > 0 { issueButton("stalled") }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { heading; issues; Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 8) {
                heading
                issues
            }
        }
    }
}

private func workflowStatusBadge(_ status: String, zh: Bool) -> (String, Color) {
    switch status {
    case "error": return (zh ? "运行中，有报错" : "Running with errors", LFGN.warning)
    case "stalled": return (zh ? "疑似停滞" : "Possibly stalled", LFGN.warning)
    case "completed": return (zh ? "已完成" : "Completed", LFGN.online)
    case "failed": return (zh ? "失败" : "Failed", LFGN.danger)
    case "interrupted": return (zh ? "已中断" : "Interrupted", LFGN.warning)
    case "running": return (zh ? "运行中" : "Running", LFGN.controlLine)
    default: return (zh ? "结果未知" : "Unknown", LFGN.controlLine)
    }
}

struct WorkflowStatus: View {
    let status: String
    let zh: Bool
    var compact = false

    var body: some View {
        let (label, color) = workflowStatusBadge(status, zh: zh)
        if status == "error" || status == "stalled" {
            HStack(spacing: 5) {
                Image(systemName: status == "error" ? "exclamationmark.triangle.fill" : "clock")
                    .font(.system(size: 11))
                if !compact { Text(label).font(.system(size: 12, weight: .medium)) }
            }.foregroundStyle(color).fixedSize().help(label)
                .accessibilityElement(children: .ignore).accessibilityLabel(label)
        } else {
            StatusIndicator(text: label, color: color, prominent: status == "failed").fixedSize()
        }
    }
}

struct SectionHeaderRow<Accessory: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    init(title: String, subtitle: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 18, weight: .regular, design: .serif))
                .foregroundStyle(LFGN.ink)
            if let subtitle, !subtitle.isEmpty {
                Text("(\(subtitle))")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(LFGN.label)
            }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                heading
                Spacer(minLength: 0)
                accessory()
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                accessory()
            }
        }
    }
}

// MARK: - Status Notice Banner (Matches LFGN left-bordered card style)

struct StatusBanner: View {
    let store: MonitorStore

    var body: some View {
        let zh = store.zh
        if store.liveStatus == .localError {
            bannerView(color: LFGN.danger, title: zh ? "本地数据异常" : "Local data error",
                       message: store.connectionError ?? "—")
        } else if let err = store.connectionError ?? store.state?.issue(zh) {
            bannerView(
                color: LFGN.danger,
                title: store.isStale
                    ? (zh ? "数据过期 · \(Fmt.stamp(store.snapshot?.timestamp))" : "Stale · \(Fmt.stamp(store.snapshot?.timestamp))")
                    : (zh ? "连接中断" : "Disconnected"),
                message: err + (store.state?.paused == true ? (zh ? " · 已暂停重试" : " · Retries paused") :
                    (store.state?.retry != nil ? (zh ? " · 等待重试" : " · Retry pending") : ""))
            )
        } else if store.isStale {
            let ref = store.state?.received ?? store.snapshot?.timestamp ?? 0
            TimelineView(.periodic(from: Date(), by: 30)) { clock in
                bannerView(
                    color: LFGN.danger,
                    title: zh ? "数据过期 · \(Fmt.stamp(store.snapshot?.timestamp))" : "Stale · \(Fmt.stamp(store.snapshot?.timestamp))",
                    message: Fmt.ago(max(0, clock.date.timeIntervalSince1970 - ref), zh: zh)
                )
            }
        } else if store.liveStatus == .offline {
            bannerView(color: LFGN.danger, title: zh ? "连接中断" : "Disconnected",
                       message: zh ? "暂时无法获取采样。" : "No live readings available.")
        } else if let failure = store.state?.storageError {
            let conflict = failure == "clockConflict"
            let last = store.state?.savedAt.map { (zh ? "上次保存 " : "Last saved ") + Fmt.stamp($0) }
            bannerView(color: LFGN.warning,
                       title: conflict ? (zh ? "采样时间与归档重叠" : "Overlapping sample time")
                                       : (zh ? "本地历史暂停保存" : "Local history not saved"),
                       message: conflict ? (zh ? "异常样本已单独保留。" : "This sample was kept separately.")
                                         : (last ?? (zh ? "实时采样继续，正在重试。" : "Live readings continue. Retrying.")))
        } else if store.state?.demo == true {
            bannerView(
                color: LFGN.gold,
                title: zh ? "演示模式" : "Demo mode",
                message: zh ? "当前展示模拟的 Lab 指标。" : "Simulated Lab telemetry."
            )
        }
    }

    private func bannerView(color: Color, title: String, message: String) -> some View {
        NativeCard(leftAccent: color, padding: 11) {
            HStack(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack { Text(title).fontWeight(.semibold); Text(message) }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).fontWeight(.semibold)
                        Text(message).fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.system(size: 13)).foregroundStyle(color == LFGN.danger ? LFGN.danger : LFGN.secondary)
                Spacer(minLength: 0)
                if color == LFGN.danger {
                    let configuration = ["unknownHost", "changed", "identity", "keyPermissions", "key", "auth", "refused"]
                    if store.state?.paused == true || configuration.contains(store.state?.errorKind ?? "") {
                        Button(store.zh ? "服务器设置…" : "Server Settings…") { store.openSettings?(.servers) }
                            .fixedSize()
                    } else {
                        Button(store.zh ? "立即重试" : "Retry now") { Task { await store.manualRefresh() } }
                            .fixedSize().disabled(store.isConnecting || store.isRefreshing)
                    }
                }
            }
        }
    }
}

// MARK: - Key-Value Micro Stat

struct MicroStat: View {
    let label: String
    let value: String
    var swatchColor: Color? = nil
    var swatchOutlined: Bool = false
    var alignment: HorizontalAlignment = .leading
    var valueColor: Color = LFGN.ink
    var emphasized = false

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            HStack(spacing: 4.5) {
                if let swatchColor {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(swatchColor)
                        .overlay {
                            if swatchOutlined {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .strokeBorder(LFGN.controlLine, lineWidth: 0.75)
                            }
                        }
                        .frame(width: 7, height: 7)
                }
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(LFGN.label)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: emphasized ? 17 : 13, weight: emphasized ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1).minimumScaleFactor(0.9)
        }
    }
}

struct DiskChange: View {
    let disk: DiskMetrics
    let hours: Int
    let zh: Bool
    var alignment: HorizontalAlignment = .trailing
    var emphasized = false

    var body: some View {
        let key = String(hours)
        let value: Double? = disk.changes?[key] ?? nil
        let age = disk.changeAges?[key]
        let duration = age.map { seconds -> String in
            let minutes = Int((seconds/60).rounded())
            if minutes == hours * 60 { return zh ? "\(hours) 小时" : "\(hours)h" }
            if hours == 1 { return zh ? "\(minutes) 分钟" : "\(minutes)m" }
            return zh ? "\(minutes/60)时\(minutes%60)分" : "\(minutes/60)h \(minutes%60)m"
        }
        let nominal = zh ? "\(hours) 小时" : "\(hours)h"
        let label = duration ?? nominal
        let detail = duration.map {
            zh ? "\(nominal)前缺少采样，按约 \($0) 的间隔计算剩余空间变化。" :
                "No \(nominal) baseline. Free space compared with the reading \($0) ago."
        } ?? (value == nil ? (zh ? "没有接近目标时间的有效磁盘读数。" : "No valid disk reading near the target time.")
                           : (zh ? "剩余空间变化" : "Change in free space"))
        MicroStat(label: zh ? "\(label)变化" : "\(label) change",
                  value: Fmt.deltaGib(value), alignment: alignment, emphasized: emphasized).help(detail)
    }
}

struct MonitorPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    var expanded = false
    @FocusState private var focusedOption: Value?
    @State private var keyboardFocus = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { option in
                let active = selection == option.0
                Button {
                    if NSApp.currentEvent?.type != .keyDown { focusedOption = nil }
                    selection = option.0
                } label: {
                    ZStack {
                        // Reserve the selected label's width so neighbors don't move.
                        Text(option.1).fontWeight(.semibold).hidden()
                        Text(option.1).fontWeight(active ? .semibold : .regular)
                    }
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .foregroundStyle(active ? LFGN.ink : LFGN.secondary)
                    .padding(.horizontal, expanded ? 3 : 10).frame(height: 26)
                    .frame(maxWidth: expanded ? .infinity : nil)
                    .background(active ? LFGN.selection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedOption, equals: option.0)
                .focusEffectDisabled()
                .overlay {
                    if keyboardFocus && focusedOption == option.0 {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(LFGN.series, lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .onChange(of: focusedOption) {
            let event = NSApp.currentEvent
            keyboardFocus = focusedOption != nil && event?.type == .keyDown && event?.modifierFlags.contains(.command) == false
        }
        .fixedSize(horizontal: !expanded, vertical: true)
        .padding(3)
        .background(LFGN.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LFGN.line))
    }
}

struct CalendarDayField: View {
    let label: String
    @Binding var date: Date

    var body: some View {
        // The native ISO-style field zero-pads both month and day. Keep the
        // user's time zone and the application's translated field label.
        DatePicker(label, selection: $date, in: ...Date(), displayedComponents: .date)
            .datePickerStyle(.stepperField)
            .environment(\.locale, Locale(identifier: "en_CA"))
            .monospacedDigit().fixedSize()
    }
}

struct CalendarFields: View {
    @Binding var dates: CalendarRange
    let zh: Bool

    var body: some View {
        let start = CalendarDayField(label: zh ? "从" : "From", date: $dates.first)
        let end = CalendarDayField(label: zh ? "至" : "Through", date: $dates.last)
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { start; end }.fixedSize()
                VStack(alignment: .leading, spacing: 10) { start; end }
            }
            if !dates.valid {
                Text(zh ? "结束日期早于开始日期。" : "End date is before start date.")
                    .foregroundStyle(LFGN.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

func monitorColumns(_ width: CGFloat, limit: Int = 3) -> [GridItem] {
    let count = min(limit, width >= 880 ? 3 : width >= 600 ? 2 : 1)
    return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
}
