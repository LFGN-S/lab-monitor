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

struct TrendsView: View {
    let store: MonitorStore
    let width: CGFloat
    @State private var cursor = TrendCursor()
    @State private var firstCard: String?
    @State private var secondCard: String?
    @State private var showSensors = false
    @State private var showDates = false
    @State private var dates = CalendarRange(first: Calendar.current.date(byAdding: .day, value: -6, to: Date())!, last: Date())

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

    private var calendarButton: some View {
        Button {
            if case let .dates(from, until) = store.trendWindow {
                dates = CalendarRange(first: from, last: until.addingTimeInterval(-1))
            }
            showDates = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar")
                if case .dates(let from, let to) = store.trendWindow {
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
                        store.trendWindow = .dates(dates.start, dates.end)
                        showDates = false
                    }.keyboardShortcut(.defaultAction).disabled(!dates.valid)
                }
            }.padding(18).frame(width: 292)
                .environment(\.locale, Locale(identifier: zh ? "zh_CN" : "en_US"))
        }
    }

    @ViewBuilder private var heading: some View {
        let title = HStack(spacing: 14) {
            Text(zh ? "历史趋势" : "Resource Trends")
                .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink).fixedSize()
            TrendTimestamp(cursor: cursor, plot: store.plot, zh: zh)
                .frame(minWidth: 116, maxWidth: .infinity, minHeight: 32, maxHeight: 32)
        }
        let periods = MonitorPicker(selection: Bindable(store).trendWindow,
                                    options: HistoryRange.allCases.map { (.preset($0), $0.label(zh: zh)) })
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title
                periods
                calendarButton.fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                title
                ViewThatFits(in: .horizontal) {
                    HStack { periods; Spacer(minLength: 6); calendarButton.fixedSize() }
                    VStack(alignment: .leading, spacing: 8) { periods; calendarButton.fixedSize() }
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
            .padding([.top, .horizontal], 20).padding(.bottom, 14)
            ScrollView {
                chartContent
                    .padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
        .onChange(of: width, initial: true) { _, w in store.chartWidth(w / 2) }
        .onChange(of: store.trendWindow) { cursor.clear() }
        .onChange(of: store.plot?.id) { cursor.refresh(store.plot) }

    }

    private var chartContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let err = store.historyError {
                Text(err).font(.system(size: 13)).foregroundStyle(LFGN.danger)
            }
            if let data = store.plot, !data.points.isEmpty {
                charts(data)
            } else if store.loadingHistory {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 200)
            } else if store.historyError == nil {
                ContentUnavailableView(zh ? "所选时段暂无数据" : "No samples in this range",
                                       systemImage: "chart.xyaxis.line")
                    .frame(maxWidth: .infinity, minHeight: 260)
            }
        }
    }

    @ViewBuilder private func charts(_ data: HistoryResponse) -> some View {
        let columns = monitorColumns(width)
        let row = columns.count == 1 ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        let disk = TrendCard(data: data, cursor: cursor, zh: zh,
                             title: zh ? "剩余空间（GiB）" : "Disk free (GiB)",
                             primary: "disk_free_gb", primaryLabel: zh ? "剩余" : "Free",
                             threshold: store.diskThreshold)
        row {
            TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "CPU（核）" : "CPU (cores)",
                      primary: "mine_cores", primaryLabel: zh ? "我的" : "Mine",
                      secondary: "total_used_cores", secondaryLabel: zh ? "总占用" : "Total",
                      capacity: data.capacities["total_cores"] ?? Double(store.snapshot?.cpu.totalCores ?? 0))
            TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "内存（GiB）" : "Memory (GiB)",
                      primary: "mem_mine_gb", primaryLabel: zh ? "我的 RSS" : "My RSS",
                      secondary: "mem_used_gb", secondaryLabel: zh ? "总占用" : "Total",
                      capacity: data.capacities["mem_total_gb"] ?? store.snapshot?.memory.totalGb ?? 0)
            if columns.count != 2 { disk }
        }
        if columns.count == 2 { disk }
        if let issue = gpuIssue(store.snapshot?.gpuStatus, zh), case .preset = store.trendWindow {
            Text(issue).font(.system(size: 13)).foregroundStyle(LFGN.danger)
        }
        let ids = gpuIDs
        let a = firstCard.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        let b = secondCard.flatMap { ids.contains($0) && $0 != a ? $0 : nil } ?? ids.first { $0 != a }
        if let a {
            if ids.count > 2 { comparison(ids, first: a, second: b) }
            let group = [a, b].compactMap { $0 }
            let capacity = group.compactMap { data.capacities[$0+"_capacity"] }.max() ??
                ((store.snapshot?.gpus ?? []).filter { group.contains($0.uuid ?? "") }.compactMap(\.totalMib).max() ?? 0) / 1024
            row {
                deviceTrend(data, a, b, "_pct", zh ? "GPU 利用率（%）" : "GPU usage (%)", 100)
                deviceTrend(data, a, b, "_gib", zh ? "显存（GiB）" : "VRAM (GiB)", ceil(capacity))
            }
        }
        DisclosureGroup(isExpanded: $showSensors) {
            if showSensors {
                VStack(spacing: 14) {
                    if data.stats["load_1m"] != nil {
                        TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "系统负载（1 分钟）" : "System load (1 min)",
                                  primary: "load_1m", primaryLabel: zh ? "负载" : "Load")
                    }
                    if let a {
                        row {
                            deviceTrend(data, a, b, "_temp", zh ? "GPU 温度（°C）" : "GPU temperature (°C)", 100)
                            deviceTrend(data, a, b, "_watts", zh ? "GPU 功耗（W）" : "GPU power (W)", 0)
                        }
                    }
                }.padding(.top, 10)
            }
        } label: {
            Text(a == nil ? (zh ? "系统负载" : "System load") :
                 (zh ? "负载、GPU 温度与功耗" : "Load, GPU temperature and power"))
                .font(.system(size: 14, weight: .medium))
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
    }

    private func deviceTrend(_ data: HistoryResponse, _ a: String, _ b: String?, _ suffix: String,
                             _ title: String, _ capacity: Double) -> some View {
        TrendCard(data: data, cursor: cursor, zh: zh, title: title,
                  primary: a + suffix, primaryLabel: label(a), secondary: b.map { $0 + suffix },
                  secondaryLabel: b.map(label), capacity: capacity, gpuSlots: [a,b].compactMap { $0 }.compactMap { data.cards[$0] })
    }
}

private struct TrendCard: View {
    let data: HistoryResponse
    let cursor: TrendCursor
    let zh: Bool
    let title: String
    let primary, primaryLabel: String
    var secondary: String? = nil
    var secondaryLabel: String? = nil
    var capacity: Double = 0
    var gpuSlots: [Int] = []
    var threshold: Double?

    var body: some View {
        let stats = [data.stats[primary], secondary.flatMap { data.stats[$0] }].compactMap { $0 }
        let minValue = stats.compactMap(\.first).min() ?? 0
        let maxValue = stats.compactMap(\.last).max() ?? 0
        let range = primary == "disk_free_gb" ? TrendValue.diskRange(minValue, maxValue) :
            0...max(1, capacity, maxValue <= capacity ? capacity : ceil(maxValue*1.05))
        let bounds = TrendScale(range, data: data)
        let style = TrendStyle(primary: primary, secondary: secondary, gpuSlots: gpuSlots, threshold: threshold, zh: zh)
        NativeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(LFGN.ink)
                    if let threshold, threshold > minValue, !stats.isEmpty {
                        Spacer(minLength: 2)
                        ThresholdLabel(limit: threshold, zh: zh)
                    }
                }.lineLimit(1).frame(height: 17)
                if stats.isEmpty {
                    Text(zh ? "暂无读数" : "No readings").foregroundStyle(LFGN.label)
                        .frame(maxWidth: .infinity, minHeight: 230)
                } else {
                    GeometryReader { geo in
                        let rect = bounds.rect(geo.size)
                        StaticCurves(data: data, scale: bounds, style: style).equatable()
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let p):
                                    cursor.move(p.x-rect.minX, width: rect.width, source: primary, data: data)
                                case .ended: cursor.clear(primary)
                                }
                            }
                            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                                cursor.move(event.location.x-rect.minX, width: rect.width, source: primary, data: data)
                            }.onEnded { _ in cursor.clear(primary) })
                    }.frame(height: 165)
                    TrendFooter(data: data, style: style, primaryLabel: primaryLabel,
                                secondaryLabel: secondaryLabel)
                        .frame(height: 55, alignment: .top)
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
}

private struct ThresholdLabel: View {
    let limit: Double
    let zh: Bool
    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Rectangle().frame(width: 4, height: 1) } }
            Text(zh ? "当前阈值 \(Fmt.cores(limit))" : "Current limit \(Fmt.cores(limit))")
        }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.danger)
            .help(zh ? "按当前阈值标记低于此值的读数。" : "Readings below the current threshold are marked in red.")
    }
}

struct StorageTrend: View {
    let data: HistoryResponse
    let threshold: Double?
    let zh: Bool

    var body: some View {
        let key = "disk_free_gb"
        let stats = data.stats[key]
        let range = TrendValue.diskRange(stats?.first ?? 0, stats?.last ?? 0)
        let scale = TrendScale(range, data: data, compact: true)
        let style = TrendStyle(primary: key, threshold: threshold, zh: zh)
        StaticCurves(data: data, scale: scale, style: style).equatable()
    }
}

private struct TrendStyle: Equatable {
    let primary: String
    var secondary: String?
    var gpuSlots: [Int] = []
    var threshold: Double?
    let zh: Bool

    // A lone odd-numbered card keeps its violet dashed line. UUID remains
    // the series key even when two historical cards have shared a slot.
    var primaryDashed: Bool { gpuSlots.first.map { !$0.isMultiple(of: 2) } ?? false }
    var secondaryDashed: Bool { !gpuSlots.isEmpty && !primaryDashed }
    var ink: Color { gpuSlots.first.map(LFGN.gpu) ?? LFGN.ink }
    var other: Color { gpuSlots.dropFirst().first.map(LFGN.gpu) ?? LFGN.series }
}

private struct TrendScale: Equatable {
    let low, high, start, end: Double
    let ticks: [Double]
    let left: CGFloat
    let compact: Bool

    init(_ range: ClosedRange<Double>, data: HistoryResponse, compact: Bool = false) {
        low = range.lowerBound
        high = range.upperBound
        start = data.start
        end = data.end
        self.compact = compact
        let step = (high - low) / 4
        let magnitude = pow(10.0, floor(log10(step)))
        let tick = ([1.0, 2.0, 2.5, 5.0, 10.0].first { $0 * magnitude >= step } ?? 10) * magnitude
        ticks = Array(stride(from: ceil(low / tick) * tick, through: high + tick * 0.001, by: tick))
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let widest = ticks.map { (Fmt.cores($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        left = compact ? 3 : max(40, ceil(widest) + 9)
    }

    func rect(_ size: CGSize) -> CGRect {
        let top: CGFloat = compact ? 21 : 9
        return CGRect(x: left, y: top, width: max(1, size.width - left - 4), height: max(1, size.height - top - 24))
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
            if let key = style.secondary, !style.secondaryDashed {
                draw(key, color: style.other, dashed: false, context: &context, rect: rect)
            }
            draw(style.primary, color: style.ink, dashed: style.primaryDashed, context: &context, rect: rect)
            if let key = style.secondary, style.secondaryDashed {
                draw(key, color: style.other, dashed: true, context: &context, rect: rect)
            }
        }
    }

    private func axes(_ ctx: inout GraphicsContext, _ r: CGRect) {
        for value in scale.ticks {
            let y = scale.y(value, in: r)
            var grid = Path()
            grid.move(to: CGPoint(x: r.minX,y: y))
            grid.addLine(to: CGPoint(x: r.maxX,y: y))
            ctx.stroke(grid, with: .color(LFGN.line), lineWidth: 0.6)
            if !scale.compact {
                let label = Text(Fmt.cores(value)).font(.system(size: 12).monospacedDigit()).foregroundColor(LFGN.label)
                ctx.draw(label, at: CGPoint(x: r.minX-6, y: y), anchor: .trailing)
            }
        }
        if scale.compact {
            let y = r.maxY + 16
            let end = Date(timeIntervalSince1970: scale.end)
            let recent = abs(end.timeIntervalSinceNow) < 120
            let labels = recent ? (style.zh ? ["24 小时前", "12 小时前", "现在"] : ["24h ago", "12h ago", "Now"]) :
                [-86400, -43200, 0].map { Fmt.shortClock(end.addingTimeInterval($0)) }
            ctx.draw(text(labels[0]), at: CGPoint(x: r.minX, y: y), anchor: .leading)
            ctx.draw(text(labels[1]), at: CGPoint(x: r.midX, y: y))
            ctx.draw(text(labels[2]), at: CGPoint(x: r.maxX, y: y), anchor: .trailing)
            ctx.draw(text((style.zh ? "最高 " : "Peak ") + Fmt.cores(data.stats[style.primary]?.last) + " GiB"),
                     at: CGPoint(x: r.minX, y: 8), anchor: .leading)
            if let limit = style.threshold {
                let caption = style.zh ? "当前阈值 \(Fmt.cores(limit)) GiB" : "\(Fmt.cores(limit)) GiB threshold"
                ctx.draw(text(caption), at: CGPoint(x: r.maxX, y: 8), anchor: .trailing)
            }
            return
        }
        let span = scale.end - scale.start
        let start = Date(timeIntervalSince1970: scale.start)
        let calendar = Calendar.current
        let end = Date(timeIntervalSince1970: scale.end)
        let last = end == calendar.startOfDay(for: end) ? end.addingTimeInterval(-1) : end
        let crossesDay = !calendar.isDate(start, inSameDayAs: last)
        let clock = span <= 86400 || !crossesDay
        let format = DateFormatter()
        format.dateFormat = clock ? "HH:mm" : (span > 31536000 ? "yy/MM" : "MM/dd")
        func label(_ date: Date, endpoint: Bool) -> String {
            let value = format.string(from: date)
            guard clock, crossesDay, endpoint else { return value }
            if calendar.isDateInToday(date) { return (style.zh ? "今天 " : "Today ") + value }
            if calendar.isDateInYesterday(date) { return (style.zh ? "昨天 " : "Yesterday ") + value }
            let parts = calendar.dateComponents([.month, .day], from: date)
            return String(format: "%02d/%02d ", parts.month ?? 0, parts.day ?? 0) + value
        }
        func text(_ value: String) -> Text {
            Text(value).font(.system(size: 12).monospacedDigit()).foregroundColor(LFGN.label)
        }
        // Treat the first and last ticks as fixed, then fit intermediate labels
        // between them. A narrow card still identifies both sides of midnight.
        let left = label(start, endpoint: true), right = label(last, endpoint: true)
        let y = r.maxY + 16
        ctx.draw(text(left), at: CGPoint(x: r.minX, y: y), anchor: .leading)
        ctx.draw(text(right), at: CGPoint(x: r.maxX, y: y), anchor: .trailing)
        func width(_ value: String) -> CGFloat {
            ctx.resolve(text(value)).measure(in: CGSize(width: 500, height: 20)).width
        }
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

    private func draw(_ key: String, color: Color, dashed: Bool, context: inout GraphicsContext, rect: CGRect) {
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
        if scale.compact, let pt = previous {
            dots.addEllipse(in: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6))
        }
        finishLine()
        if style.gpuSlots.isEmpty { context.fill(fill, with: .color(color.opacity(0.065))) }
        let opacity = Double(spikesCount) > rect.width*0.4 ? 0.24 : 0.82
        let stroke = StrokeStyle(lineWidth: dashed ? 1.9 : 1.6, lineCap: dashed ? .butt : .round,
                                 lineJoin: .round, dash: dashed ? [6, 4] : [])
        if dashed {
            var separator = stroke
            separator.lineWidth += 1.2
            context.stroke(line, with: .color(LFGN.surface), style: separator)
        }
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
        let rect = model.scale.rect(CGSize(width: bounds.width, height: 165)).offsetBy(dx: 0, dy: 27)
        let x = model.scale.x(point.ts, in: rect)
        let rule = NSBezierPath()
        rule.move(to: CGPoint(x: x, y: rect.minY))
        rule.line(to: CGPoint(x: x, y: rect.maxY))
        rule.setLineDash([3, 3], count: 2, phase: 0)
        NSColor(LFGN.label).setStroke()
        rule.stroke()

        let top = bounds.height - 55
        NSColor(LFGN.surface).setFill()
        NSRect(x: -1, y: top-2, width: bounds.width+2, height: 59).fill()

        func row(_ key: String, _ label: String, _ color: Color, _ secondary: Bool) {
            let sample = model.data.series[key]?[i]
            let value = sample?.mean
            if let value {
                let size: CGFloat = secondary ? 8 : 6
                let y = model.scale.y(value, in: rect)
                NSColor(value < (style.threshold ?? -.infinity) ? LFGN.danger : color).setFill()
                NSBezierPath(ovalIn: CGRect(x: x-size/2, y: y-size/2, width: size, height: size)).fill()
            }
            let y = top + (style.secondary == nil ? 19 : (secondary ? 32 : 6))
            NSColor(color).setFill()
            if secondary ? style.secondaryDashed : style.primaryDashed {
                CGRect(x: 0, y: y+6.5, width: 6, height: 2).fill()
                CGRect(x: 8, y: y+6.5, width: 6, height: 2).fill()
            } else {
                CGRect(x: 0, y: y+6.5, width: 12, height: 2).fill()
            }
            text(label, y: y+1, x: 19)
            let reading: String
            if let sample, point.count != nil {
                // All three numbers use the axis unit printed in the card title.
                reading = Fmt.cores(sample.mean) + "  [" + Fmt.cores(sample.low) + " – " + Fmt.cores(sample.high) + "]"
            } else if key.hasSuffix("_gib") { reading = Fmt.mib(value.map { $0 * 1024 }) }
            else if key.hasSuffix("_pct") { reading = Fmt.pct(value) }
            else if key.hasSuffix("_gb") { reading = Fmt.gib(value) }
            else if key.hasSuffix("_temp") { reading = value.map { Fmt.cores($0) + " °C" } ?? "—" }
            else if key.hasSuffix("_watts") { reading = value.map { Fmt.cores($0) + " W" } ?? "—" }
            else { reading = Fmt.cores(value) }
            let inset = (label as NSString).size(withAttributes: [.font:labelFont]).width + 25
            text(reading, y: y, available: max(20,bounds.width-inset))
        }

        if let label = model.secondaryLabel, let key = style.secondary {
            row(key, label, style.other, true)
        }
        row(style.primary, model.primaryLabel, style.ink, false)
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
                Text(zh ? "最低" : "Min")
                Text(zh ? "平均" : "Avg")
                Text(zh ? "最高" : "Max")
            }.foregroundStyle(LFGN.label)
            row(primaryLabel, style.primary, style.ink, style.primaryDashed)
            if let label = secondaryLabel, let key = style.secondary {
                row(label, key, style.other, style.secondaryDashed)
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(LFGN.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.9)
    }

    private func row(_ label: String, _ key: String, _ color: Color, _ dashed: Bool) -> some View {
        GridRow {
            HStack(spacing: 5) {
                HStack(spacing: dashed ? 2 : 0) {
                    Rectangle().frame(width: 6)
                    Rectangle().frame(width: 6)
                }.frame(height: 2).foregroundStyle(color)
                Text(label)
            }.frame(maxWidth: .infinity, alignment: .leading)
            ForEach(0..<3, id: \.self) { i in
                if let stats = data.stats[key], stats.count == 3 {
                    let value = stats[i]
                    Text(value > 0 && value < 0.001 ? "<0.001" :
                        value > 0 && value < 0.1 ? String(format: "%.3f", value) : Fmt.cores(value))
                } else { Text("—") }
            }
        }
    }
}
