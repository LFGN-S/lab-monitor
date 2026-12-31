import SwiftUI
import AppKit

// Only the readouts and the transparent cursor layer observe these properties.
@MainActor
final class TrendCursor {
    private let observers = NSHashTable<NSView>.weakObjects()
    private(set) var index: Int?
    private var owner: String?
    private var timestamp: Double?

    fileprivate func attach(_ view: NSView, replacing previous: TrendCursor?) {
        if previous !== self {
            previous?.observers.remove(view)
            observers.add(view)
        }
        view.needsDisplay = true
    }

    func move(_ x: CGFloat, width: CGFloat, source: String, data: HistoryResponse) {
        guard width > 0 else { return }
        owner = source
        let next = data.index(at: data.start + (data.end - data.start) * Double(x / width))
        timestamp = next.map { data.points[$0].ts }
        if index != next { index = next; invalidate() }
    }

    // A sliding time window can evict points at the beginning or re-bin them.
    // Keep the inspected instant rather than the old array position.
    func refresh(_ data: HistoryResponse?) {
        guard let timestamp else { return }
        guard let data, let next = data.index(at: timestamp) else { clear(); return }
        if index != next { index = next; invalidate() }
    }

    func clear(_ source: String? = nil) {
        if let source, source != owner { return }
        owner = nil
        timestamp = nil
        if index != nil { index = nil; invalidate() }
    }

    private func invalidate() {
        for view in observers.allObjects { view.needsDisplay = true }
    }

    func selection(_ data: HistoryResponse) -> Int? {
        guard let index, data.points.indices.contains(index) else { return nil }
        return index
    }
}

// Keep pointer moves out of SwiftUI layout, including the shared time label.
private struct TrendTimestamp: NSViewRepresentable {
    let cursor: TrendCursor
    let plot: HistoryResponse?
    let zh: Bool

    func makeNSView(context: Context) -> TimestampView { TimestampView(frame: .zero) }
    func updateNSView(_ view: TimestampView, context: Context) {
        cursor.attach(view, replacing: view.model?.cursor)
        view.model = self
    }

    final class TimestampView: NSView {
        var model: TrendTimestamp?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard let model, let data = model.plot, let i = model.cursor.selection(data) else { return }
            let point = data.points[i]
            var stamp = Fmt.stamp(point.ts)
            if let from = point.first, let to = point.last {
                let first = Date(timeIntervalSince1970: from), last = Date(timeIntervalSince1970: to)
                let range = Fmt.shortClock(first) + "–" + Fmt.shortClock(last)
                let day = Fmt.archiveDay(first)
                stamp = bounds.width >= 170 ? day + " " + range : range
                if !Calendar.current.isDate(first, inSameDayAs: last) {
                    stamp = bounds.width >= 205 ? Fmt.fullStamp(from) + "–" + Fmt.fullStamp(to) :
                        Fmt.archiveDay(first).suffix(5) + "–" + Fmt.archiveDay(last).suffix(5)
                }
            }
            let time = NSAttributedString(string: stamp, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor(LFGN.secondary)])
            var y = (bounds.height - time.size().height) / 2
            if let count = point.count {
                func caption(_ string: String) -> NSAttributedString {
                    NSAttributedString(string: string, attributes: [
                        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(LFGN.label)])
                }
                let x = time.size().width + 8
                let full = caption(model.zh ? "\(count) 次均值" : "Avg · \(count) samples")
                let text = x + full.size().width <= bounds.width ? full :
                    caption(model.zh ? "均值 · \(count)" : "Avg · \(count)")
                if x + text.size().width <= bounds.width {
                    text.draw(at: CGPoint(x: x, y: y + 1))
                } else {
                    y = 0
                    text.draw(at: CGPoint(x: 0, y: 16))
                }
            }
            time.draw(at: CGPoint(x: 0, y: y))
        }
    }
}

struct TrendRangePicker: View {
    @Binding var selection: TrendWindow
    let zh: Bool
    var compact = false
    @State private var showDates = false
    @State private var dates = CalendarRange(first: Calendar.current.date(byAdding: .day, value: -6, to: Date())!, last: Date())

    private var calendarButton: some View {
        Button {
            if case let .dates(from, until) = selection {
                dates = CalendarRange(first: from, last: until.addingTimeInterval(-1))
            }
            showDates = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar")
                if case .dates(let from, let to) = selection {
                    let last = to.addingTimeInterval(-1)
                    Text(Fmt.archiveDay(from) + " – " + Fmt.archiveDay(last))
                        .font(.system(size: 12).monospacedDigit())
                }
            }.frame(minHeight: 23)
        }
        .help(zh ? "自定义日期范围" : "Custom dates")
        .accessibilityLabel(zh ? "自定义日期范围" : "Custom dates")
        .popover(isPresented: $showDates) {
            VStack(alignment: .leading, spacing: 14) {
                Text(zh ? "自定义日期" : "Custom dates").font(.headline)
                CalendarFields(dates: $dates, zh: zh)
                HStack {
                    Button(zh ? "取消" : "Cancel") { showDates = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(zh ? "查看" : "Show") {
                        selection = .dates(dates.start, dates.end)
                        showDates = false
                    }.keyboardShortcut(.defaultAction).disabled(!dates.valid)
                }
            }.padding(18).frame(width: 292)
                .environment(\.locale, Locale(identifier: zh ? "zh_CN" : "en_US"))
        }
    }

    var body: some View {
        let periods = MonitorPicker(selection: $selection,
                                    options: HistoryRange.allCases.map { (.preset($0), $0.label(zh: zh)) },
                                    expanded: compact)
        if compact, case .dates = selection {
            VStack(alignment: .trailing, spacing: 8) { periods; calendarButton }
        } else {
            HStack(spacing: 10) { periods; calendarButton.fixedSize() }
        }
    }
}

struct TrendsView: View {
    let store: MonitorStore
    let width: CGFloat
    private let contentLimit: CGFloat = 1280
    private let columnGap: CGFloat = 14
    @State private var cursor = TrendCursor()
    @State private var firstCard: String?
    @State private var secondCard: String?

    private var zh: Bool { store.zh }
    private var gpuIDs: [String] {
        let cards = store.plot?.cards ?? [:]
        return cards.keys.sorted { (cards[$0] ?? 0, $0) < (cards[$1] ?? 0, $1) }
    }
    private func label(_ id: String) -> String {
        let cards = store.plot?.cards ?? [:]
        let index = cards[id] ?? 0
        let repeated = cards.values.filter { $0 == index }.count > 1
        return "GPU \(index)" + (repeated ? " · \(id.suffix(4))" : "")
    }

    @ViewBuilder private var heading: some View {
        let title = HStack(spacing: 14) {
            Text(zh ? "历史趋势" : "Resource Trends")
                .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink).fixedSize()
            TrendTimestamp(cursor: cursor, plot: store.plot, zh: zh)
                .frame(minWidth: 116, maxWidth: .infinity, minHeight: 32, maxHeight: 32)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title
                TrendRangePicker(selection: Bindable(store).trendWindow, zh: zh).fixedSize()
            }
            VStack(alignment: .trailing, spacing: 10) {
                title
                ViewThatFits(in: .horizontal) {
                    TrendRangePicker(selection: Bindable(store).trendWindow, zh: zh).fixedSize()
                    TrendRangePicker(selection: Bindable(store).trendWindow, zh: zh, compact: true)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                StatusBanner(store: store)
                heading
            }
            .frame(maxWidth: contentLimit)
            .padding(.horizontal, LFGN.contentInset)
            .frame(maxWidth: .infinity)
            .padding(.top, 20).padding(.bottom, 14)
            GeometryReader { area in
                StableScrollView {
                    chartContent(height: area.size.height)
                        .frame(maxWidth: contentLimit)
                        .padding(.bottom, 20)
                }
            }
        }
        .onChange(of: width, initial: true) { _, w in store.chartWidth(w / (w < 600 ? 1 : 2)) }
        .onChange(of: store.trendWindow) { cursor.clear() }
        .onChange(of: store.plot?.id) { cursor.refresh(store.plot) }

    }

    private func chartContent(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let err = store.historyError {
                Text(err).font(.system(size: 13)).foregroundStyle(LFGN.danger)
            }
            if let data = store.plot, !data.points.isEmpty {
                charts(data, height: height)
            } else if store.loadingHistory {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 200)
            } else if store.historyError == nil {
                ContentUnavailableView(zh ? "所选时段暂无数据" : "No samples in this range",
                                       systemImage: "chart.xyaxis.line")
                    .frame(maxWidth: .infinity, minHeight: 260)
            }
        }
    }

    // Leave extra window height below the charts instead of stretching them.
    private func plotHeights(columns: Int, metrics: Int, room: CGFloat) -> (host: CGFloat, lane: CGFloat) {
        let card = (min(width, contentLimit) - columnGap * CGFloat(columns - 1)) / CGFloat(columns)
        let plot = card - 2 * TrendCard.inset - TrendScale.axisWidth
        let host = min(columns == 3 ? 248 : 205, (plot / 1.62).rounded() + TrendScale.axisHeight)
        guard columns == 3, metrics > 0 else { return (host, 62) }
        let available = room - TrendCard.overhead - 16 - 36 - CGFloat(metrics) * 11
        let lane = min(60, max(49, floor((available - host) / CGFloat(metrics))))
        return (min(host, max(146, available - CGFloat(metrics) * lane)), lane)
    }

    @ViewBuilder private func charts(_ data: HistoryResponse, height: CGFloat) -> some View {
        let columns = monitorColumns(width).count
        let row = columns == 1 ? AnyLayout(VStackLayout(spacing: columnGap)) :
                                 AnyLayout(HStackLayout(alignment: .top, spacing: columnGap))
        let ids = gpuIDs
        let a = firstCard.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        let b = secondCard.flatMap { ids.contains($0) && $0 != a ? $0 : nil } ?? ids.first { $0 != a }
        let group = [a, b].compactMap { $0 }
        let hasLoad = data.stats["load_1m"] != nil
        let hasTemp = group.contains { data.stats[$0+"_temp"] != nil }
        let hasPower = group.contains { data.stats[$0+"_watts"] != nil }
        let room = height - 20 - (ids.count > 2 ? 44 : 0)
        let gpuCharts = a == nil ? 0 : 2 + (hasTemp ? 1 : 0) + (hasPower ? 1 : 0)
        let heights = plotHeights(columns: columns, metrics: gpuCharts, room: room)

        let load = TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "系统负载（1 分钟）" : "System load (1 min)",
                             primary: "load_1m", primaryLabel: zh ? "负载" : "Load", plotHeight: heights.host)
        row {
            TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "CPU（核）" : "CPU (cores)",
                      primary: "mine_cores", primaryLabel: zh ? "我的" : "Mine",
                      secondary: "total_used_cores", secondaryLabel: zh ? "总占用" : "Total",
                      capacity: data.capacities["total_cores"] ?? Double(store.snapshot?.cpu.totalCores ?? 0),
                      plotHeight: heights.host)
            TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "内存（GiB）" : "Memory (GiB)",
                      primary: "mem_mine_gb", primaryLabel: zh ? "我的 RSS" : "My RSS",
                      secondary: "mem_used_gb", secondaryLabel: zh ? "总占用" : "Total", plotHeight: heights.host)
            if hasLoad && columns != 2 { load }
        }
        if hasLoad && columns == 2 { load }
        if let issue = gpuIssue(store.snapshot?.gpuStatus, zh), case .preset = store.trendWindow {
            Text(issue).font(.system(size: 13)).foregroundStyle(LFGN.danger)
        }
        if let a {
            if ids.count > 2 { comparison(ids, first: a, second: b) }
            let capacity = group.compactMap { data.capacities[$0+"_capacity"] }.max() ??
                ((store.snapshot?.gpus ?? []).filter { group.contains($0.uuid ?? "") }.compactMap(\.totalMib).max() ?? 0) / 1024
            GPUTrends(data: data, cursor: cursor, zh: zh, width: min(width, contentLimit), gap: columnGap,
                      devices: group.map { ($0, label($0)) }, laneHeight: heights.lane,
                      capacity: ceil(capacity), temperature: hasTemp, power: hasPower)
        }
    }

    private func comparison(_ ids: [String], first: String, second: String?) -> some View {
        HStack {
            Text(zh ? "显卡对比" : "Compare GPUs")
            Picker("GPU A", selection: Binding(get: { first }, set: { next in
                if next == second { secondCard = first }
                firstCard = next
                cursor.clear()
            })) {
                ForEach(ids, id: \.self) { Text(label($0)).tag($0) }
            }
            if let second {
                Picker("GPU B", selection: Binding(get: { second }, set: { next in
                    if next == first { firstCard = second }
                    secondCard = next
                    cursor.clear()
                })) {
                    ForEach(ids, id: \.self) { Text(label($0)).tag($0) }
                }
            }
            Spacer(minLength: 0)
        }.labelsHidden().fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, LFGN.sectionInset)
    }

}

// One column per device. Both share the time cursor, metric limits and expansion.
private struct GPUTrends: View {
    let data: HistoryResponse
    let cursor: TrendCursor
    let zh: Bool
    let width, gap: CGFloat
    let devices: [(id: String, label: String)]
    let laneHeight, capacity: Double
    let temperature, power: Bool
    @State private var expanded: String?

    private var paired: Bool { devices.count > 1 && width >= 880 }
    private var columnWidth: CGFloat { paired ? (width - gap) / 2 : width }
    private var small: Bool { columnWidth < 510 }
    private var gutter: CGFloat { small ? 5 : 9 }
    private var nameWidth: CGFloat { small ? 96 : 106 }
    private var statWidth: CGFloat { small ? 39 : 44 }

    var body: some View {
        let layout = paired ? AnyLayout(HStackLayout(alignment: .top, spacing: gap))
                            : AnyLayout(VStackLayout(spacing: gap))
        layout {
            ForEach(devices, id: \.id) { device in
                let lane = device.id == devices.first?.id ? 0 : 1
                NativeCard(padding: 0) {
                    VStack(spacing: 0) {
                        HStack(spacing: gutter) {
                            HStack(spacing: 6) {
                                Capsule().fill(lane == 0 ? LFGN.ink : LFGN.series).frame(width: 12, height: 3)
                                Text(device.label).font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1).minimumScaleFactor(0.8)
                            }.frame(width: nameWidth, alignment: .leading)
                            Canvas { context, size in
                                StaticCurves.timeAxis(&context, rect: CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 0),
                                                      y: size.height / 2, start: data.start, end: data.end, zh: zh)
                            }
                            stats(nil)
                        }.frame(height: 36)
                        metric(lane, "_pct", zh ? "利用率" : "Usage", "%", 100)
                        metric(lane, "_gib", zh ? "显存" : "VRAM", " GiB", capacity)
                        if temperature { metric(lane, "_temp", zh ? "温度" : "Temperature", " °C", 100) }
                        if power { metric(lane, "_watts", zh ? "功耗" : "Power", " W", 0) }
                    }
                    .padding(.horizontal, TrendCard.inset)
                    .foregroundStyle(LFGN.ink)
                }
            }
        }
    }

    @ViewBuilder private func metric(_ lane: Int, _ suffix: String, _ title: String, _ unit: String, _ capacity: Double) -> some View {
        let peak = devices.compactMap { data.stats[$0.id + suffix]?.last }.max() ?? 0
        // A single watt of variation should not rescale the whole comparison.
        let top = suffix == "_watts" ? max(25, ceil(peak / 25) * 25)
                                    : max(1, peak <= capacity ? capacity : ceil(peak * 1.05))
        let open = expanded == suffix
        let device = devices[lane]
        let key = device.id + suffix
        let scale = TrendScale(0...top, data: data, lane: true)
        let style = TrendStyle(primary: key, lane: lane, zh: zh)
        Divider()
        HStack(spacing: gutter) {
            Button { expanded = open ? nil : suffix } label: {
                HStack(spacing: 4) {
                    DisclosureArrow(open: open)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 13, weight: .medium))
                        Text("0–" + Fmt.cores(top) + unit)
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
                    }.lineLimit(1).minimumScaleFactor(0.85)
                }
                .frame(width: nameWidth, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? (zh ? "已展开" : "Expanded") : (zh ? "已折叠" : "Collapsed"))
            TrendPlot(data: data, cursor: cursor, scale: scale, style: style)
                .overlay {
                    Readout(data: data, cursor: cursor, scale: scale, style: style,
                            primaryLabel: device.label, secondaryLabel: nil).allowsHitTesting(false)
                }
            stats(key)
        }
        .frame(height: open ? 126 : laneHeight)
        .padding(.vertical, 5)
    }

    private func stats(_ key: String?) -> some View {
        let names = zh ? ["最低", "平均", "最高"] : ["Min", "Avg", "Max"]
        return HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                let values = key.flatMap { data.stats[$0] }
                Text(key == nil ? names[i] : TrendFooter.stat(values, i))
                    .frame(width: statWidth, alignment: .trailing)
            }
        }
        .font(.system(size: 12).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(key == nil ? LFGN.label : LFGN.ink)
    }
}

private struct TrendCard: View {
    static let inset: CGFloat = 12, gap: CGFloat = 6, titleHeight: CGFloat = 17, footerHeight: CGFloat = 55
    static let overhead = 2 * (inset + gap) + titleHeight + footerHeight

    let data: HistoryResponse
    let cursor: TrendCursor
    let zh: Bool
    let title: String
    let primary, primaryLabel: String
    var secondary: String? = nil
    var secondaryLabel: String? = nil
    var capacity: Double = 0
    var threshold: Double?
    var plotHeight: CGFloat = 165

    @ViewBuilder var body: some View {
        if primary == "disk_free_gb" {
            content
        } else {
            NativeCard(padding: Self.inset) { content }
        }
    }

    private var content: some View {
        let stats = [data.stats[primary], secondary.flatMap { data.stats[$0] }].compactMap { $0 }
        let minValue = stats.compactMap(\.first).min() ?? 0
        let maxValue = stats.compactMap(\.last).max() ?? 0
        let range: ClosedRange<Double> = switch primary {
        case "disk_free_gb": TrendValue.diskRange(minValue, maxValue)
        case "mem_mine_gb": TrendValue.memoryRange(peak: maxValue)
        default: 0...max(1, capacity, maxValue <= capacity ? capacity : ceil(maxValue*1.05))
        }
        let bounds = TrendScale(range, data: data, intervals: primary == "mem_mine_gb" ? 5 : 4)
        let style = TrendStyle(primary: primary, secondary: secondary, threshold: threshold, zh: zh)
        return VStack(alignment: .leading, spacing: Self.gap) {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(LFGN.ink)
                if let threshold, !stats.isEmpty {
                    Spacer(minLength: 2)
                    ThresholdLabel(limit: threshold, zh: zh, crossed: threshold > minValue)
                }
            }.lineLimit(1).frame(height: Self.titleHeight)
            if stats.isEmpty {
                Text(zh ? "暂无读数" : "No readings").foregroundStyle(LFGN.label)
                    .frame(maxWidth: .infinity, minHeight: plotHeight + Self.gap + Self.footerHeight)
            } else {
                TrendPlot(data: data, cursor: cursor, scale: bounds, style: style)
                    .frame(height: plotHeight)
                TrendFooter(data: data, style: style, primaryLabel: primaryLabel, secondaryLabel: secondaryLabel)
                    .frame(height: Self.footerHeight, alignment: .top)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                if !stats.isEmpty {
                    Readout(data: data, cursor: cursor, scale: bounds, style: style,
                            primaryLabel: primaryLabel, secondaryLabel: secondaryLabel)
                        .allowsHitTesting(false)
                }
            }
    }

}

private struct ThresholdLabel: View {
    let limit: Double
    let zh, crossed: Bool
    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Rectangle().frame(width: 4, height: 1) } }
            Text(zh ? "阈值 \(Fmt.cores(limit)) GiB" : "Limit \(Fmt.cores(limit)) GiB")
        }.font(.system(size: 12).monospacedDigit()).foregroundStyle(crossed ? LFGN.danger : LFGN.label)
            .help(zh ? "按当前阈值标记低于此值的读数。" : "Readings below the current threshold are marked in red.")
    }
}

struct StorageTrend: View {
    let store: MonitorStore
    let plotHeight: CGFloat
    @State private var cursor = TrendCursor()

    var body: some View {
        let zh = store.zh
        VStack(alignment: .leading, spacing: 8) {
            if let error = store.historyError {
                Text(error).font(.system(size: 12)).foregroundStyle(LFGN.danger).lineLimit(2).help(error)
            }
            if let data = store.plot {
                TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "剩余空间（GiB）" : "Free space (GiB)",
                          primary: "disk_free_gb", primaryLabel: zh ? "剩余" : "Free",
                          threshold: store.diskThreshold, plotHeight: plotHeight)
                Text(zh ? "最近 7 天" : "Last 7 days").font(.system(size: 12)).foregroundStyle(LFGN.label)
            } else if store.loadingHistory {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: plotHeight)
            } else if store.historyError == nil {
                Text(zh ? "暂无读数" : "No readings").foregroundStyle(LFGN.label)
            }
        }.onChange(of: store.plot?.id) { cursor.refresh(store.plot) }
    }
}

private struct TrendStyle: Equatable {
    let primary: String
    var secondary: String?
    var lane: Int?
    var threshold: Double?
    let zh: Bool

    var primaryColor: Color { lane == 1 ? LFGN.series : LFGN.ink }
}

private struct TrendPlot: View {
    let data: HistoryResponse
    let cursor: TrendCursor
    let scale: TrendScale
    let style: TrendStyle

    var body: some View {
        GeometryReader { geo in
            let rect = scale.rect(geo.size)
            StaticCurves(data: data, scale: scale, style: style).equatable()
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        cursor.move(p.x - rect.minX, width: rect.width, source: style.primary, data: data)
                    case .ended: cursor.clear(style.primary)
                    }
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    cursor.move(event.location.x - rect.minX, width: rect.width, source: style.primary, data: data)
                }.onEnded { _ in cursor.clear(style.primary) })
        }
    }
}

private struct TrendScale: Equatable {
    static let axisWidth: CGFloat = 44, axisHeight: CGFloat = 33
    let low, high, start, end: Double
    let ticks: [Double]
    let left: CGFloat
    let lane: Bool

    init(_ range: ClosedRange<Double>, data: HistoryResponse, intervals: Double = 4, lane: Bool = false) {
        low = range.lowerBound
        high = range.upperBound
        start = data.start
        end = data.end
        self.lane = lane
        if lane { ticks = []; left = 4; return }
        let step = (high - low) / intervals
        let magnitude = pow(10.0, floor(log10(step)))
        let tick = ([1.0, 2.0, 2.5, 5.0, 10.0].first { $0 * magnitude >= step } ?? 10) * magnitude
        ticks = Array(stride(from: ceil(low / tick) * tick, through: high + tick * 0.001, by: tick))
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let widest = ticks.map { (Fmt.cores($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        left = max(Self.axisWidth - 4, ceil(widest) + 9)
    }

    func rect(_ size: CGSize) -> CGRect {
        CGRect(x: left, y: lane ? 4 : 9, width: max(1, size.width - left - 4),
               height: max(1, size.height - (lane ? 8 : Self.axisHeight)))
    }
    func x(_ ts: Double, in rect: CGRect) -> CGFloat {
        rect.minX + (ts-start)/max(end-start, 1) * rect.width
    }
    func y(_ value: Double, in rect: CGRect) -> CGFloat {
        rect.maxY - (value-low)/(high-low) * rect.height
    }
}

// Rendering occurs on data/geometry changes, never in response to the shared cursor.
private struct StaticCurves: View, Equatable {
    let data: HistoryResponse
    let scale: TrendScale
    let style: TrendStyle

    static func ==(a: Self, b: Self) -> Bool {
        a.data.id == b.data.id && a.scale == b.scale && a.style == b.style
    }

    var body: some View {
        Canvas { context, size in
            let rect = scale.rect(size)
            axes(&context, rect)
            if let limit = style.threshold, limit > scale.low, limit < scale.high {
                let y = scale.y(limit, in: rect)
                var line = Path()
                line.move(to: CGPoint(x: rect.minX, y: y))
                line.addLine(to: CGPoint(x: rect.maxX, y: y))
                context.stroke(line, with: .color(LFGN.danger.opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let key = style.secondary {
                draw(key, color: LFGN.series, context: &context, rect: rect)
            }
            draw(style.primary, color: style.primaryColor, context: &context, rect: rect)
        }
    }

    private func axes(_ ctx: inout GraphicsContext, _ r: CGRect) {
        if scale.lane {
            var grid = Path()
            for y in [r.minY, r.midY, r.maxY] {
                grid.move(to: CGPoint(x: r.minX, y: y))
                grid.addLine(to: CGPoint(x: r.maxX, y: y))
            }
            ctx.stroke(grid, with: .color(LFGN.line.opacity(0.65)), lineWidth: 0.5)
            return
        }
        for value in scale.ticks {
            let y = scale.y(value, in: r)
            var grid = Path()
            grid.move(to: CGPoint(x: r.minX,y: y))
            grid.addLine(to: CGPoint(x: r.maxX,y: y))
            ctx.stroke(grid, with: .color(LFGN.line), lineWidth: 0.6)
            let label = Text(Fmt.cores(value)).font(.system(size: 12).monospacedDigit()).foregroundColor(LFGN.label)
            ctx.draw(label, at: CGPoint(x: r.minX-6, y: y), anchor: .trailing)
        }
        Self.timeAxis(&ctx, rect: r, y: r.maxY + 16, start: scale.start, end: scale.end, zh: style.zh)
    }

    static func timeAxis(_ ctx: inout GraphicsContext, rect r: CGRect, y: CGFloat,
                         start from: Double, end until: Double, zh: Bool) {
        let span = until - from
        let start = Date(timeIntervalSince1970: from)
        let calendar = Calendar.current
        let end = Date(timeIntervalSince1970: until)
        let last = end == calendar.startOfDay(for: end) ? end.addingTimeInterval(-1) : end
        let crossesDay = !calendar.isDate(start, inSameDayAs: last)
        let clock = span <= 86400 || !crossesDay
        let format = DateFormatter()
        format.dateFormat = clock ? "HH:mm" : (span > 31536000 ? "yy/MM" : "MM/dd")
        func label(_ date: Date, endpoint: Bool, numeric: Bool = false) -> String {
            let value = format.string(from: date)
            guard clock, crossesDay, endpoint else { return value }
            if !numeric {
                if calendar.isDateInToday(date) { return (zh ? "今天 " : "Today ") + value }
                if calendar.isDateInYesterday(date) { return (zh ? "昨天 " : "Yesterday ") + value }
            }
            let parts = calendar.dateComponents([.month, .day], from: date)
            return String(format: "%02d/%02d ", parts.month ?? 0, parts.day ?? 0) + value
        }
        var labelSize: CGFloat = 12
        func text(_ value: String) -> Text {
            Text(value).font(.system(size: labelSize).monospacedDigit()).foregroundColor(LFGN.label)
        }
        func width(_ value: String) -> CGFloat {
            ctx.resolve(text(value)).measure(in: CGSize(width: 500, height: 20)).width
        }
        // Treat the first and last ticks as fixed, then fit intermediate labels
        // between them. A narrow card still identifies both sides of midnight.
        var left = label(start, endpoint: true), right = label(last, endpoint: true)
        if clock && crossesDay && width(left) + width(right) + 10 > r.width {
            left = label(start, endpoint: true, numeric: true)
            right = label(last, endpoint: true, numeric: true)
            if width(left) + width(right) + 10 > r.width { labelSize = 11 }
        }
        ctx.draw(text(left), at: CGPoint(x: r.minX, y: y), anchor: .leading)
        ctx.draw(text(right), at: CGPoint(x: r.maxX, y: y), anchor: .trailing)
        let middleWidth = width(clock ? "00:00" : "00/00")
        let inset = max(width(left), width(right)) + middleWidth/2 + 6
        let divisions = max(1, min(4, Int(r.width / inset)))
        var previous = left
        for i in 1..<divisions {
            let f = Double(i) / Double(divisions)
            let value = label(start.addingTimeInterval(f*span), endpoint: false)
            guard value != previous, value != right else { continue }
            ctx.draw(text(value), at: CGPoint(x: r.minX + r.width*f, y: y))
            previous = value
        }
    }

    private func draw(_ key: String, color: Color, context: inout GraphicsContext, rect: CGRect) {
        guard let values = data.series[key] else { return }
        var line = Path(), fill = Path(), spikes = Path(), dots = Path()
        var first: CGPoint?, previous: CGPoint?
        var pixel = -1, minimum = CGFloat.infinity, maximum = -CGFloat.infinity, spikesCount = 0
        func finishPixel() {
            guard let pt = previous, maximum-minimum > 0.5 else { return }
            spikes.move(to: CGPoint(x: pt.x,y: minimum))
            spikes.addLine(to: CGPoint(x: pt.x,y: maximum))
            spikesCount += 1
        }
        func finishLine() {
            finishPixel()
            if let a = first, let b = previous {
                if Int(a.x * 2) == Int(b.x * 2) {
                    dots.addEllipse(in: CGRect(x: a.x-1.7,y: a.y-1.7,width: 3.4,height: 3.4))
                }
                fill.addLine(to: CGPoint(x: b.x,y: rect.maxY))
                fill.closeSubpath()
            }
            first = nil; previous = nil; pixel = -1
        }
        for i in data.points.indices {
            let sample = data.points[i]
            if sample.gap == true { finishLine() }
            guard let value = values[i] else {
                if first != nil { finishLine() }
                continue
            }
            let pt = CGPoint(x: scale.x(sample.ts, in: rect), y: scale.y(value.mean, in: rect))
            // Bin each curve independently at the actual plot width. Preserve the
            // entire min/max envelope, including sub-pixel spikes and archived peaks.
            let x = Int(pt.x * 2)
            if pixel != x {
                finishPixel()
                pixel = x
                minimum = .infinity
                maximum = -.infinity
            }
            minimum = min(minimum, scale.y(value.high, in: rect))
            maximum = max(maximum, scale.y(value.low, in: rect))
            if first == nil {
                first = pt
                line.move(to: pt)
                fill.move(to: CGPoint(x: pt.x,y: rect.maxY))
                fill.addLine(to: pt)
            } else if let last = previous, Int(last.x * 2) != x {
                line.addLine(to: pt)
                fill.addLine(to: pt)
            }
            previous = pt
        }
        if style.primary == "disk_free_gb", let pt = previous {
            dots.addEllipse(in: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6))
        }
        finishLine()
        context.fill(fill, with: .color(color.opacity(scale.lane ? 0.10 : 0.065)))
        let opacity = Double(spikesCount) > rect.width*0.4 ? 0.24 : 0.82
        let stroke = StrokeStyle(lineWidth: scale.lane ? 1.25 : 1.6, lineCap: .round, lineJoin: .round)
        func paint(_ ctx: inout GraphicsContext, _ tint: Color) {
            ctx.stroke(spikes, with: .color(tint.opacity(opacity)), lineWidth: 1.05)
            ctx.stroke(line, with: .color(tint), style: stroke)
            ctx.fill(dots, with: .color(tint))
        }
        paint(&context, color)
        // Clip the actual path (including the min/max envelope), never a whole
        // time range based on the current alarm state.
        if let limit = style.threshold, limit > scale.low {
            let edge = scale.y(limit, in: rect)
            var below = context
            below.clip(to: Path(CGRect(x: rect.minX-4, y: edge, width: rect.width+8, height: rect.maxY-edge+4)))
            paint(&below, LFGN.danger)
        }
    }
}

// The card only invalidates its transparent layer on pointer movement.
// Keep AppKit drawing separate from SwiftUI's layout and chart dependencies.
private struct Readout: NSViewRepresentable {
    let data: HistoryResponse
    let cursor: TrendCursor
    let scale: TrendScale
    let style: TrendStyle
    let primaryLabel: String
    let secondaryLabel: String?

    func makeNSView(context: Context) -> ReadoutView { ReadoutView(frame: .zero) }
    func updateNSView(_ view: ReadoutView, context: Context) {
        cursor.attach(view, replacing: view.model?.cursor)
        view.model = self
    }
}

private final class ReadoutView: NSView {
    var model: Readout?
    private let labelFont = NSFont.systemFont(ofSize: 13)
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let model, let i = model.cursor.selection(model.data) else { return }
        let point = model.data.points[i], style = model.style
        let plotTop = model.scale.lane ? 0 : TrendCard.titleHeight + TrendCard.gap
        let footerHeight = TrendCard.footerHeight
        let top = bounds.height - footerHeight
        let size = model.scale.lane ? bounds.size : CGSize(width: bounds.width, height: top - TrendCard.gap - plotTop)
        let rect = model.scale.rect(size).offsetBy(dx: 0, dy: plotTop)
        let x = model.scale.x(point.ts, in: rect)
        let rule = NSBezierPath()
        rule.move(to: CGPoint(x: x, y: rect.minY))
        rule.line(to: CGPoint(x: x, y: rect.maxY))
        rule.setLineDash([3, 3], count: 2, phase: 0)
        NSColor(LFGN.label).setStroke()
        rule.stroke()

        if model.scale.lane {
            let sample = model.data.series[style.primary]?[i]
            if let sample {
                let y = model.scale.y(sample.mean, in: rect)
                NSColor(style.primaryColor).setFill()
                NSBezierPath(ovalIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)).fill()
            }
            let value = reading(sample, key: style.primary, grouped: point.count != nil)
            let label = NSAttributedString(string: value, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor(LFGN.ink)])
            let width = min(bounds.width, ceil(label.size().width) + 10)
            let left = x > bounds.midX ? 0 : bounds.width - width
            let box = CGRect(x: left, y: bounds.midY - 9, width: width, height: 18)
            NSColor(LFGN.surface).withAlphaComponent(0.94).setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            label.draw(in: box.insetBy(dx: 5, dy: 2))
            return
        }

        NSColor(LFGN.surface).setFill()
        NSRect(x: -1, y: top-2, width: bounds.width+2, height: footerHeight+4).fill()
        let disk = style.primary == "disk_free_gb"
        if disk {
            let stamp = if let from = point.first, let to = point.last {
                Fmt.fullStamp(from) + " – " + Fmt.fullStamp(to)
            } else { Fmt.fullStamp(point.ts) }
            text(stamp, y: top+6, x: 0)
        }

        func row(_ key: String, _ label: String, _ color: Color, _ secondary: Bool) {
            let sample = model.data.series[key]?[i]
            let value = sample?.mean
            if let value {
                let size: CGFloat = secondary ? 8 : 6
                let y = model.scale.y(value, in: rect)
                NSColor(value < (style.threshold ?? -.infinity) ? LFGN.danger : color).setFill()
                NSBezierPath(ovalIn: CGRect(x: x-size/2, y: y-size/2, width: size, height: size)).fill()
            }
            let y = top + (disk || secondary ? 32 : (style.secondary == nil ? 19 : 6))
            NSColor(color).setFill()
            CGRect(x: 0, y: y+6.5, width: 12, height: 2).fill()
            text(label, y: y+1, x: 19)
            let reading = self.reading(sample, key: key, grouped: point.count != nil)
            let inset = (label as NSString).size(withAttributes: [.font:labelFont]).width + 25
            text(reading, y: y, available: max(20,bounds.width-inset))
        }

        if let label = model.secondaryLabel, let key = style.secondary {
            row(key, label, LFGN.series, true)
        }
        row(style.primary, model.primaryLabel, style.primaryColor, false)
    }

    private func reading(_ sample: TrendValue?, key: String, grouped: Bool) -> String {
        guard let sample else { return "—" }
        let value = sample.mean
        if grouped {
            return Fmt.cores(value) + "  [" + Fmt.cores(sample.low) + " – " + Fmt.cores(sample.high) + "]"
        }
        if key.hasSuffix("_gib") { return Fmt.mib(value * 1024) }
        if key.hasSuffix("_pct") { return Fmt.pct(value) }
        if key.hasSuffix("_gb") { return Fmt.gib(value) }
        if key.hasSuffix("_temp") { return Fmt.cores(value) + " °C" }
        if key.hasSuffix("_watts") { return Fmt.cores(value) + " W" }
        return Fmt.cores(value)
    }

    private func text(_ string: String, y: CGFloat, x: CGFloat? = nil, available: CGFloat? = nil) {
        var font = x == nil ? valueFont : labelFont
        if let available {
            let size = (string as NSString).size(withAttributes: [.font:font]).width
            if size > available {
                font = .monospacedDigitSystemFont(ofSize: max(10,floor(font.pointSize*available/size)), weight:.medium)
            }
        }
        let label = NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: NSColor(LFGN.ink)])
        label.draw(at: CGPoint(x: x ?? (bounds.width - label.size().width), y: y))
    }
}

private struct TrendFooter: View {
    let data: HistoryResponse
    let style: TrendStyle
    let primaryLabel: String
    let secondaryLabel: String?
    private var zh: Bool { style.zh }

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 5) {
            GridRow {
                Color.clear.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                Text(zh ? "最低" : "Min").frame(minWidth: 34, alignment: .trailing)
                Text(zh ? "平均" : "Avg").frame(minWidth: 34, alignment: .trailing)
                Text(zh ? "最高" : "Max").frame(minWidth: 34, alignment: .trailing)
            }.foregroundStyle(LFGN.label)
            row(primaryLabel, style.primary, style.primaryColor)
            if let label = secondaryLabel, let key = style.secondary {
                row(label, key, LFGN.series)
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(LFGN.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.9)
    }

    static func stat(_ values: [Double]?, _ index: Int) -> String {
        guard let values, values.count == 3 else { return "—" }
        let value = values[index]
        if value > 0 && value < 0.001 { return "<0.001" }
        return value > 0 && value < 0.1 ? String(format: "%.3f", value) : Fmt.cores(value)
    }

    private func row(_ label: String, _ key: String, _ color: Color) -> some View {
        GridRow {
            HStack(spacing: 5) {
                Rectangle().frame(width: 12, height: 2).foregroundStyle(color)
                Text(label)
            }.frame(maxWidth: .infinity, alignment: .leading)
            ForEach(0..<3, id: \.self) { i in
                Text(Self.stat(data.stats[key], i))
            }
        }
    }
}
