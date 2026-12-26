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
            let time = NSAttributedString(string: Fmt.stamp(point.ts), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor(LFGN.secondary)])
            time.draw(at: CGPoint(x: 0, y: 3))
            if let count = point.count {
                let caption = model.zh ? "\(count) 次均值" : "Avg · \(count) samples"
                NSAttributedString(string: caption, attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(LFGN.label)
                ]).draw(at: CGPoint(x: time.size().width+8, y: 4))
            }
        }
    }
}

struct TrendsView: View {
    let store: MonitorStore
    let width: CGFloat
    @State private var cursor = TrendCursor()
    @State private var selectedPair = 0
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
                .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink)
            TrendTimestamp(cursor: cursor, plot: store.plot, zh: zh)
                .frame(width: 222, height: 22)
        }
        let periods = MonitorPicker(selection: Bindable(store).trendWindow,
                                    options: HistoryRange.allCases.map { (.preset($0), $0.label(zh: zh)) })
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title.fixedSize()
                Spacer(minLength: 6)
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
        .onChange(of: store.trendWindow) { cursor.clear(); selectedPair = 0 }
        .onChange(of: store.plot?.id) { cursor.refresh(store.plot) }
        .onChange(of: gpuIDs.count) { _, count in selectedPair = min(selectedPair, max(0, count - 1) / 2) }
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
                             alert: store.diskAlertActive && data.end >= Date().timeIntervalSince1970 - 3600)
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
        if let first = ids.first {
            let pair = min(selectedPair, (ids.count - 1) / 2)
            if ids.count > 2 {
                Picker(zh ? "显卡组" : "Compare", selection: Binding(get: { pair }, set: { selectedPair = $0; cursor.clear() })) {
                    ForEach(0..<((ids.count + 1) / 2), id: \.self) { index in
                        Text(ids.dropFirst(index * 2).prefix(2).map(label).joined(separator: "  /  ")).tag(index)
                    }
                }.fixedSize()
            }
            let group = ids.dropFirst(pair*2).prefix(2)
            let a = group.first ?? first, b = group.dropFirst().first
            let capacity = group.compactMap { data.capacities[$0+"_capacity"] }.max() ??
                ((store.snapshot?.gpus ?? []).filter { group.contains($0.uuid ?? "") }.compactMap(\.totalMib).max() ?? 0) / 1024
            row {
                TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "GPU 利用率（%）" : "GPU usage (%)",
                          primary: a+"_pct", primaryLabel: label(a), secondary: b.map { $0+"_pct" },
                          secondaryLabel: b.map(label), capacity: 100, dashed: true)
                TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "显存（GiB）" : "VRAM (GiB)",
                          primary: a+"_gib", primaryLabel: label(a), secondary: b.map { $0+"_gib" },
                          secondaryLabel: b.map(label), capacity: ceil(capacity), dashed: true)
            }
        }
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
    var dashed = false
    var alert = false

    var body: some View {
        let stats = [data.stats[primary], secondary.flatMap { data.stats[$0] }].compactMap { $0 }
        let minValue = stats.compactMap(\.first).min() ?? 0
        let maxValue = stats.compactMap(\.last).max() ?? 0
        let low = primary == "disk_free_gb" ? max(0, floor(minValue - max(1, maxValue-minValue)*0.1)) : 0
        let high = max(low+1, capacity, maxValue <= capacity ? capacity : ceil(maxValue*1.05))
        let bounds = TrendScale(low: low, high: high, start: data.start, end: data.end)
        let style = TrendStyle(primary: primary, secondary: secondary, dashed: dashed, alert: alert, zh: zh)
        NativeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(LFGN.ink)
                    .lineLimit(1).frame(height: 17)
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

private struct TrendStyle: Equatable {
    let primary: String
    let secondary: String?
    let dashed: Bool
    let alert: Bool
    let zh: Bool
    var ink: Color { alert ? LFGN.danger : LFGN.ink }
}

private struct TrendScale: Equatable {
    let low, high, start, end: Double
    func rect(_ size: CGSize) -> CGRect {
        let left: CGFloat = high >= 10000 ? 49 : 40
        return CGRect(x: left, y: 9, width: max(1, size.width - left - 4), height: max(1, size.height - 33))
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
            if let key = style.secondary, !style.dashed {
                draw(key, color: LFGN.series, dashed: false, context: &context, rect: rect)
            }
            draw(style.primary, color: style.ink, dashed: false, context: &context, rect: rect)
            if let key = style.secondary, style.dashed {
                // Draw the dashed GPU last, so both cards remain visible at equal usage.
                draw(key, color: LFGN.series, dashed: true, context: &context, rect: rect)
            }
        }
    }

    private func axes(_ ctx: inout GraphicsContext, _ r: CGRect) {
        let step = (scale.high - scale.low) / 4
        let magnitude = pow(10.0, floor(log10(step)))
        let tick = ([1.0, 2.0, 2.5, 5.0, 10.0].first { $0 * magnitude >= step } ?? 10) * magnitude
        let first = ceil(scale.low / tick) * tick
        for value in stride(from: first, through: scale.high + tick*0.001, by: tick) {
            let y = scale.y(value, in: r)
            var grid = Path()
            grid.move(to: CGPoint(x: r.minX,y: y))
            grid.addLine(to: CGPoint(x: r.maxX,y: y))
            ctx.stroke(grid, with: .color(LFGN.line), lineWidth: 0.6)
            let label = Text(Fmt.cores(value)).font(.system(size: 12).monospacedDigit()).foregroundColor(LFGN.label)
            ctx.draw(label, at: CGPoint(x: r.minX-6, y: y), anchor: .trailing)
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
                if a.x == b.x {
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
        finishLine()
        context.fill(fill, with: .color(color.opacity(0.075)))
        let opacity = Double(spikesCount) > rect.width*0.4 ? 0.24 : 0.82
        context.stroke(spikes, with: .color(color.opacity(opacity)), lineWidth: 1.05)
        context.stroke(line, with: .color(color),
                       style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round, dash: dashed ? [5,5] : []))
        context.fill(dots, with: .color(color))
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
            let value = model.data.series[key]?[i]?.mean
            if let value {
                let size: CGFloat = secondary ? 8 : 6
                let y = model.scale.y(value, in: rect)
                NSColor(color).setFill()
                NSBezierPath(ovalIn: CGRect(x: x-size/2, y: y-size/2, width: size, height: size)).fill()
            }
            let y = top + (style.secondary == nil ? 19 : (secondary ? 32 : 6))
            NSColor(color).setFill()
            if secondary && style.dashed {
                CGRect(x: 0, y: y+6.5, width: 6, height: 2).fill()
                CGRect(x: 8, y: y+6.5, width: 6, height: 2).fill()
            } else {
                CGRect(x: 0, y: y+6.5, width: 12, height: 2).fill()
            }
            text(label, y: y+1, x: 19)
            let reading: String
            if key.hasSuffix("_gib") { reading = Fmt.mib(value.map { $0 * 1024 }) }
            else if key.hasSuffix("_pct") { reading = Fmt.pct(value) }
            else if key.hasSuffix("_gb") { reading = Fmt.gib(value) }
            else { reading = Fmt.cores(value) }
            text(reading, y: y)
        }

        if let label = model.secondaryLabel, let key = style.secondary {
            row(key, label, LFGN.series, true)
        }
        row(style.primary, model.primaryLabel, style.ink, false)
    }

    private func text(_ string: String, y: CGFloat, x: CGFloat? = nil) {
        let label = NSAttributedString(string: string, attributes: [
            .font: x == nil ? valueFont : labelFont, .foregroundColor: NSColor(LFGN.ink)])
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
            row(primaryLabel, style.primary, style.ink, false)
            if let label = secondaryLabel, let key = style.secondary {
                row(label, key, LFGN.series, style.dashed)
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
