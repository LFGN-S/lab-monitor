import SwiftUI
import AppKit
import Charts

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
    static let online      = dynamic(light: 0x327458, dark: 0x83C7A2)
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

struct SparkPoint: Identifiable {
    let id: String
    let segment: Int
    let date: Date
    let value: Double
}

struct MiniSparkline: View {
    let points: [HistoryPoint]
    let extractor: (HistoryPoint) -> Double?
    let color: Color
    var minY: Double? = 0
    var maxY: Double? = nil

    private var seriesPoints: [SparkPoint] {
        var result: [SparkPoint] = []
        var segment = 0
        var prevMissing = false
        for p in points {
            guard let v = extractor(p), v.isFinite else {
                prevMissing = true
                continue
            }
            if prevMissing || p.gap == true {
                segment += 1
                prevMissing = false
            }
            result.append(SparkPoint(id: "\(segment)-\(p.ts)", segment: segment, date: p.date, value: v))
        }
        return result
    }

    private func domain(_ data: [SparkPoint]) -> ClosedRange<Double> {
        let vals = data.map(\.value)
        let lo = minY ?? max(0, (vals.min() ?? 0) * 0.98)
        let rawHi = max(maxY ?? 0, vals.max() ?? 1)
        let hi = max(lo + 1, rawHi * 1.05)
        return lo...hi
    }

    var body: some View {
        let data = seriesPoints
        if data.count >= 2 {
            let yDomain = domain(data)
            Chart(data) { pt in
                AreaMark(
                    x: .value("Time", pt.date),
                    yStart: .value("Base", yDomain.lowerBound),
                    yEnd: .value("Val", pt.value),
                    series: .value("Seg", pt.segment)
                )
                .interpolationMethod(.linear)
                .foregroundStyle(color.opacity(0.08))

                LineMark(
                    x: .value("Time", pt.date),
                    y: .value("Val", pt.value),
                    series: .value("Seg", pt.segment)
                )
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                .foregroundStyle(color)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: yDomain)
            .chartLegend(.hidden)
            .frame(height: 30)
        } else {
            Rectangle()
                .fill(LFGN.paper)
                .frame(height: 30)
        }
    }
}

// MARK: - Section Title Header (Restrained Serif Accent + Crisp Mono Count)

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
        if let err = store.connectionError ?? store.state?.issue(zh) {
            bannerView(
                color: LFGN.danger,
                title: store.isStale
                    ? (zh ? "数据过期 · \(Fmt.stamp(store.snapshot?.timestamp))" : "Stale · \(Fmt.stamp(store.snapshot?.timestamp))")
                    : (zh ? "连接中断" : "Disconnected"),
                message: err + (store.state?.paused == true ? (zh ? " · 已暂停重试" : " · Retries paused") :
                    (store.state?.retry.map { zh ? " · \($0) 秒后重试" : " · Retry in \($0)s" } ?? ""))
            )
        } else if store.isStale {
            let ref = store.state?.received ?? store.snapshot?.timestamp ?? 0
            let age = max(0, store.now.timeIntervalSince1970 - ref)
            bannerView(
                color: LFGN.danger,
                title: zh ? "数据过期 · \(Fmt.stamp(store.snapshot?.timestamp))" : "Stale · \(Fmt.stamp(store.snapshot?.timestamp))",
                message: Fmt.ago(age, zh: zh)
            )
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
                Text(title)
                    .font(.system(size: 13).weight(.semibold))
                    .foregroundStyle(color == LFGN.danger ? LFGN.danger : LFGN.ink)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(color == LFGN.danger ? LFGN.danger : LFGN.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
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

    var body: some View {
        let key = String(hours)
        let value: Double? = disk.changes?[key] ?? nil
        let age = disk.changeAges?[key]
        let duration = age.map { seconds -> String in
            let minutes = Int((seconds/60).rounded())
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
                  value: Fmt.deltaGib(value), alignment: alignment).help(detail)
    }
}

struct MonitorPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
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
                    .padding(.horizontal, 10).frame(height: 26)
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
        .fixedSize()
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
        CalendarDayField(label: zh ? "从" : "From", date: $dates.first)
        CalendarDayField(label: zh ? "至" : "Through", date: $dates.last)
        if !dates.valid {
            Text(zh ? "结束日期早于开始日期。" : "End date is before start date.")
                .foregroundStyle(LFGN.danger)
        }
    }
}

func monitorColumns(_ width: CGFloat, limit: Int = 3) -> [GridItem] {
    let count = min(limit, width >= 880 ? 3 : width >= 600 ? 2 : 1)
    return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
}
