import SwiftUI
import AppKit

// Only the readouts and the transparent cursor layer observe these properties.
@MainActor @Observable
final class TrendCursor {
    private(set) var index: Int?
    private var owner: String?
    @ObservationIgnored private var timestamp: Double?

    func readingIndex(_ data: HistoryResponse) -> Int? {
        owner == nil ? data.points.indices.last : selection(data)
    }

    func move(_ x: CGFloat, width: CGFloat, source: String, data: HistoryResponse) {
        guard width > 0 else { return }
        owner = source
        let next = data.index(at: data.start + (data.end - data.start) * Double(x / width))
        timestamp = next.map { data.points[$0].ts }
        if index != next { index = next }
    }

    // A sliding time window can evict points at the beginning or re-bin them.
    // Keep the inspected instant rather than the old array position.
    func refresh(_ data: HistoryResponse?) {
        guard let timestamp else { return }
        guard let data, let next = data.index(at: timestamp) else { clear(); return }
        if index != next { index = next }
    }

    func clear(_ source: String? = nil) {
        if let source, source != owner { return }
        owner = nil
        timestamp = nil
        index = nil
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
    let rangeLabel: String?
    let zh: Bool

    func makeNSView(context: Context) -> TimestampView { TimestampView(frame: .zero) }
    func updateNSView(_ view: TimestampView, context: Context) {
        view.model = self
        view.index = cursor.index
        view.needsDisplay = true
    }

    final class TimestampView: NSView {
        var model: TrendTimestamp?
        var index: Int?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard let model else { return }
            // Share the timestamp's fixed space with the active date range.
            guard let data = model.plot, let i = index, data.points.indices.contains(i) else {
                if let range = model.rangeLabel {
                    let caption = bounds.width < 170 ? range.replacingOccurrences(of: " – ", with: " –\n") : range
                    let text = NSAttributedString(string: caption, attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                        .foregroundColor: NSColor(LFGN.label)])
                    text.draw(at: CGPoint(x: 0, y: (bounds.height - text.size().height) / 2))
                }
                return
            }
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
        CalendarAction(title: zh ? "自定义日期范围" : "Custom dates", range: selection.calendarRange) {
            if let current = selection.calendarRange { dates = current }
            showDates = true
        }
        .popover(isPresented: $showDates) {
            VStack(alignment: .leading, spacing: 14) {
                Text(zh ? "自定义日期" : "Custom dates").font(.headline)
                CalendarFields(dates: $dates, zh: zh)
                HStack {
                    Button(zh ? "取消" : "Cancel") { showDates = false }
                        .modifier(ClickPointer()).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(zh ? "查看" : "Show") {
                        selection = .dates(dates.start, dates.end)
                        showDates = false
                    }.modifier(ClickPointer()).keyboardShortcut(.defaultAction).disabled(!dates.valid)
                }
            }.padding(18).frame(width: 292)
                .environment(\.locale, Locale(identifier: zh ? "zh_CN" : "en_US"))
        }
    }

    var body: some View {
        let periods = MonitorPicker(selection: $selection,
                                    options: HistoryRange.allCases.map { (.preset($0), $0.label(zh: zh)) },
                                    expanded: compact)
        HStack(spacing: 10) { periods; calendarButton }
    }
}

private extension View {
    func trendAnchor(_ target: TrendTarget, highlight: TrendTarget?) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(LFGN.series, lineWidth: 1)
                .opacity(highlight == target ? 0.60 : 0)
                .allowsHitTesting(false)
        }.id(target)
    }
}

struct TrendsView: View {
    let store: MonitorStore
    let width: CGFloat
    private let contentLimit: CGFloat = 1280
    private let columnGap: CGFloat = 14
    @State private var cursor = TrendCursor()
    @State private var sensor: String?
    @State private var highlight: TrendTarget?
    @State private var didReveal = false

    private var destination: TrendTarget? {
        store.plot?.points.isEmpty == false ? store.trendTarget : nil
    }
    private var zh: Bool { store.zh }

    @ViewBuilder private var heading: some View {
        let title = HStack(spacing: 14) {
            Text(zh ? "历史趋势" : "Resource Trends")
                .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink).fixedSize()
            TrendTimestamp(cursor: cursor, plot: store.plot, rangeLabel: store.trendWindow.calendarRange?.label, zh: zh)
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
                ScrollViewReader { scroll in
                    StableScrollView {
                        chartContent(height: area.size.height)
                            .frame(maxWidth: contentLimit)
                            .padding(.bottom, 20)
                    }
                    .task(id: destination) {
                        guard let target = destination, !didReveal else { highlight = nil; return }
                        didReveal = true
                        highlight = target
                        scroll.scrollTo(target, anchor: .center)
                        do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
                        withAnimation(.easeOut(duration: 0.22)) { highlight = nil }
                    }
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

    // Decide the layout before a click. Short or stacked cards share a fixed plot area.
    private func plotHeights(columns: Int, devices: Int, room: CGFloat) -> (host: CGFloat, gpu: CGFloat, sensor: CGFloat?) {
        let card = (min(width, contentLimit) - columnGap * CGFloat(columns - 1)) / CGFloat(columns)
        let ideal = (card - 2 * TrendCard.inset - TrendScale.axisWidth) / 1.62 + TrendScale.axisHeight
        var host = min(columns == 3 ? 248 : 205, ideal.rounded()) + TrendCard.overhead
        if columns == 3 && devices > 0 {
            host = max(258, min(host, floor((room - 36) / 1.87)))
        }
        let gpu = max(246, (host * 0.87).rounded())
        let available = floor(room - host - gpu - 36 - 8) - 2
        let below = columns == 3 && devices <= 2 && available >= 72
        return (host - TrendCard.overhead, below ? gpu : max(300, gpu), below ? min(110, available) : nil)
    }

    @ViewBuilder private func charts(_ data: HistoryResponse, height: CGFloat) -> some View {
        let columns = monitorColumns(width).count
        let row = columns == 1 ? AnyLayout(VStackLayout(spacing: columnGap)) :
                                 AnyLayout(HStackLayout(alignment: .top, spacing: columnGap))
        let group = store.displayedGPUs(data)
        let hasLoad = data.stats["load_1m"] != nil
        let heights = plotHeights(columns: columns, devices: data.cards.count, room: height)

        let load = TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "系统负载（1 分钟）" : "System load (1 min)",
                             primary: "load_1m", primaryLabel: zh ? "负载" : "Load", plotHeight: heights.host)
            .trendAnchor(.load, highlight: highlight)
        row {
            TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "CPU（核）" : "CPU (cores)",
                      primary: "mine_cores", primaryLabel: zh ? "我的" : "Mine",
                      secondary: "total_used_cores", secondaryLabel: zh ? "总占用" : "Total",
                      capacity: data.capacities["total_cores"] ?? Double(store.snapshot?.cpu.totalCores ?? 0),
                      plotHeight: heights.host)
                .trendAnchor(.cpu, highlight: highlight)
            TrendCard(data: data, cursor: cursor, zh: zh, title: zh ? "内存（GiB）" : "Memory (GiB)",
                      primary: "mem_mine_gb", primaryLabel: zh ? "我的 RSS" : "My RSS",
                      secondary: "mem_used_gb", secondaryLabel: zh ? "总占用" : "Total", plotHeight: heights.host)
                .trendAnchor(.memory, highlight: highlight)
            if hasLoad && columns != 2 { load }
        }
        if hasLoad && columns == 2 { load }
        if let issue = gpuIssue(store.snapshot?.gpuStatus, zh), case .preset = store.trendWindow {
            Text(issue).font(.system(size: 13)).foregroundStyle(LFGN.danger)
        }
        if !group.isEmpty {
            GPUTrends(store: store, data: data, cursor: cursor, width: min(width, contentLimit),
                      height: heights.gpu, gap: columnGap, sensorHeight: heights.sensor,
                      group: group, highlight: highlight, sensor: $sensor)
        }
    }
}

private struct GPUTrends: View {
    let store: MonitorStore
    let data: HistoryResponse
    let cursor: TrendCursor
    let width, height, gap: CGFloat
    let sensorHeight: CGFloat?
    let group: [String]
    let highlight: TrendTarget?
    @Binding var sensor: String?

    private var zh: Bool { store.zh }
    private var paired: Bool { group.count == 2 && width >= 880 }
    private var sideBySide: Bool { group.count == 1 && width >= 720 }
    private var ids: [String] { data.deviceIDs }
    private func live(_ id: String) -> GPUMetrics? {
        store.snapshot?.gpus?.first { $0.uuid == id }
    }
    private func label(_ id: String) -> String {
        guard let slot = data.cards[id] else { return "GPU" }
        let repeated = data.cards.values.filter { $0 == slot }.count > 1
        return "GPU \(slot)" + (repeated ? " · \(id.suffix(4))" : "")
    }
    private func capacity(_ id: String) -> Double? {
        data.capacities[id + "_capacity"] ?? live(id)?.totalMib.map { $0 / 1024 }
    }
    private func peak(_ suffix: String) -> Double {
        group.compactMap { data.stats[$0 + suffix]?.last }.max() ?? 0
    }

    var body: some View {
        let layout = paired ? AnyLayout(HStackLayout(alignment: .top, spacing: gap))
                            : AnyLayout(VStackLayout(spacing: gap))
        if ids.count > 2 { deviceList }
        let range = TrendValue.vramRange(peak: max(peak("_gib"), peak("_mine_gib")),
                                         capacity: group.compactMap(capacity).max())
        layout {
            ForEach(group, id: \.self) { id in
                card(id, range: range).trendAnchor(.gpu(id), highlight: highlight)
            }
        }
    }

    // The roster stays in slot order. Changing a comparison never reorders it.
    private var deviceList: some View {
        GPUQuickStats.grid(count: ids.count, width: width, zh: zh) { tile in
            ForEach(ids, id: \.self) { id in
                let selected = group.contains(id)
                Button { select(id, at: selected && group.last == id ? 0 : 1) } label: {
                    GPUQuickStats(title: label(id), utilization: data.latest(id + "_pct"),
                                  used: data.latest(id + "_gib").map { $0 * 1024 },
                                  total: capacity(id).map { $0 * 1024 },
                                  mine: data.latest(id + "_mine_gib").map { $0 * 1024 },
                                  temperature: data.latest(id + "_temp"), tile: tile,
                                  selected: selected, zh: zh)
                        .contentShape(Rectangle())
                }
                .buttonStyle(InteractiveStyle(card: tile))
                .help(selected ? (zh ? "交换对比位置" : "Swap comparison slots") :
                        (zh ? "加入对比" : "Compare with first device"))
                .contextMenu {
                    ForEach(group.indices, id: \.self) { i in
                        Button((zh ? "替换 " : "Replace ") + label(group[i])) { select(id, at: i) }
                            .disabled(group[i] == id)
                    }
                }
            }
        }
    }

    private func select(_ id: String, at slot: Int) {
        cursor.clear()
        store.compareGPU(id, at: slot)
    }

    @ViewBuilder private func identity(_ id: String) -> some View {
        let name = Text(label(id)).font(.system(size: 14, weight: .semibold)).foregroundStyle(LFGN.ink)
        if ids.count > 2, let slot = group.firstIndex(of: id) {
            Menu {
                ForEach(ids, id: \.self) { other in
                    Button(label(other)) { select(other, at: slot) }.disabled(other == id)
                }
            } label: { name }
            .menuStyle(.borderlessButton).fixedSize().modifier(ClickPointer())
        } else { name }
    }

    private func card(_ id: String, range: ClosedRange<Double>) -> some View {
        let usage = zh ? "利用率" : "Utilization"
        let vram = zh ? "显存" : "VRAM"
        let temp = zh ? "温度" : "Temperature"
        let power = zh ? "功耗" : "Power"
        let mine = zh ? "我的" : "Mine"
        let total = zh ? "总占用" : "Total"
        let tempPresent = group.contains { data.stats[$0 + "_temp"] != nil }
        let powerPresent = group.contains { data.stats[$0 + "_watts"] != nil }
        let sensors = tempPresent || powerPresent
        let expanded = sensor.flatMap { key in (key == "_temp" ? tempPresent : powerPresent) ? key : nil }
        let axis = TrendScale.timeHeight
        let showTime = expanded == nil
        // The toolbar stays at the same coordinates. In a tight window, put
        // the extra plot above it and split the existing space between plots.
        let inline = sensorHeight == nil && !showTime
        let room = height - 2 * TrendCard.inset - 19 - 8 - (sensors ? 42 : 0) - axis
        let mainRows: CGFloat = sideBySide ? 1 : 2
        let rows = mainRows + (inline ? 1 : 0)
        let plot = (room - mainRows * 18 - (rows - 1) * 8) / rows
        let layout = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 20))
                                : AnyLayout(VStackLayout(spacing: 8))
        let pct = TrendStyle(primary: id + "_pct", neutral: true, zh: zh)
        let memory = TrendStyle(primary: id + "_mine_gib", secondary: id + "_gib", zh: zh)
        return NativeCard(padding: TrendCard.inset) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    identity(id)
                    Spacer(minLength: 4)
                    HStack(spacing: 6) {
                        let model = live(id)?.shortName
                        if let model {
                            Text(model.replacingOccurrences(of: " Generation", with: ""))
                                .lineLimit(1).help(model)
                        }
                        if let cap = capacity(id), cap > 0 {
                            Text((model == nil ? "" : "·  ") + Fmt.gib(cap)).fixedSize()
                        }
                    }.font(.system(size: 12)).foregroundStyle(LFGN.label)
                    TrendStats(data: data, zh: zh, rows: [
                        (usage + " (%)", pct.primary), (vram + " · " + mine, memory.primary),
                        (vram + " · " + total, id + "_gib"),
                        (temp + " (°C)", id + "_temp"), (power + " (W)", id + "_watts")
                    ])
                }.frame(height: 19)
                layout {
                    VStack(spacing: 0) {
                        HStack {
                            Text(usage)
                            Spacer()
                            TrendReading(data: data, cursor: cursor, key: pct.primary)
                        }.frame(height: 18)
                        TrendPlot(data: data, cursor: cursor,
                                  scale: TrendScale(0...100, data: data, compact: true, timeAxis: sideBySide && showTime),
                                  style: pct)
                            .frame(height: plot + (sideBySide && !inline ? axis : 0))
                    }
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Text(vram).fixedSize()
                            Spacer(minLength: 0)
                            TrendReading(data: data, cursor: cursor, key: memory.primary, label: mine, color: LFGN.ink)
                            TrendReading(data: data, cursor: cursor, key: id + "_gib", label: total, color: LFGN.series)
                        }.frame(height: 18)
                        TrendPlot(data: data, cursor: cursor,
                                  scale: TrendScale(range, data: data, compact: true, timeAxis: showTime),
                                  style: memory)
                            .frame(height: plot + (inline ? 0 : axis))
                    }
                }.font(.system(size: 13, weight: .medium))
                if sensors {
                    if let expanded, inline {
                        sensorPlot(id, expanded, height: plot + axis)
                    }
                    Divider()
                    HStack(spacing: 14) {
                        if tempPresent { sensorButton(id, "_temp", temp, "thermometer.medium") }
                        if tempPresent && powerPresent { Divider().frame(height: 16) }
                        if powerPresent { sensorButton(id, "_watts", power, "bolt") }
                    }.frame(height: 25)
                    if let expanded, let sensorHeight {
                        sensorPlot(id, expanded, height: sensorHeight)
                    }
                }
            }
            .foregroundStyle(LFGN.ink)
        }
    }

    private func sensorPlot(_ id: String, _ key: String, height: CGFloat) -> some View {
        let top = key == "_temp" ? max(100, ceil(peak(key))) : max(25, ceil(peak(key) / 25) * 25)
        return TrendPlot(data: data, cursor: cursor, scale: TrendScale(0...top, data: data, compact: true),
                         style: TrendStyle(primary: id + key, neutral: true, zh: zh))
            .frame(height: height)
    }

    private func sensorButton(_ id: String, _ key: String, _ title: String, _ symbol: String) -> some View {
        Button {
            cursor.clear()
            sensor = sensor == key ? nil : key
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 14)
                    .foregroundStyle(sensor == key ? LFGN.series : LFGN.ink)
                Text(title).foregroundStyle(sensor == key ? LFGN.series : LFGN.label).fixedSize()
                Spacer(minLength: 2)
                TrendReading(data: data, cursor: cursor, key: id + key)
            }
            .font(.system(size: 12)).padding(.horizontal, 5)
            .frame(minWidth: 0, maxWidth: .infinity).frame(height: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(InteractiveStyle())
        .accessibilityValue(sensor == key ? (zh ? "已展开" : "Expanded") : (zh ? "已折叠" : "Collapsed"))
        .help(zh ? "切换趋势图" : "Toggle trend")
    }
}

private struct TrendCard: View {
    static let inset: CGFloat = 12, gap: CGFloat = 6, titleHeight: CGFloat = 19, footerHeight: CGFloat = 48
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
        var rows = [(primaryLabel, primary)]
        if let secondaryLabel, let secondary { rows.append((secondaryLabel, secondary)) }
        let disk = primary == "disk_free_gb"
        return VStack(alignment: .leading, spacing: Self.gap) {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(LFGN.ink)
                if let threshold, !stats.isEmpty {
                    Spacer(minLength: 2)
                    ThresholdLabel(limit: threshold, zh: zh, crossed: threshold > minValue)
                } else if !disk && !stats.isEmpty {
                    Spacer(minLength: 2)
                    TrendStats(data: data, zh: zh, rows: rows)
                }
            }.lineLimit(1).frame(height: Self.titleHeight)
            if stats.isEmpty {
                Text(zh ? "暂无读数" : "No readings").foregroundStyle(LFGN.label)
                    .frame(maxWidth: .infinity, minHeight: plotHeight + Self.gap + Self.footerHeight)
            } else {
                TrendPlot(data: data, cursor: cursor, scale: bounds, style: style)
                    .frame(height: plotHeight)
                TrendLegend(data: data, cursor: cursor, rows: rows, disk: disk, zh: zh)
                    .frame(height: disk ? 55 : Self.footerHeight)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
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
    var neutral = false
    var threshold: Double?
    let zh: Bool

    var primaryColor: Color { neutral ? LFGN.secondary : LFGN.ink }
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
                .overlay {
                    CursorMarks(data: data, cursor: cursor, scale: scale, style: style)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .modifier(ClickPointer(chart: true))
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
    static let axisWidth: CGFloat = 44, axisHeight: CGFloat = 33, timeHeight: CGFloat = 21
    let low, high, start, end: Double
    let ticks: [Double]
    let left: CGFloat
    let compact, timeAxis: Bool

    init(_ range: ClosedRange<Double>, data: HistoryResponse, intervals: Double = 4, compact: Bool = false, timeAxis: Bool = true) {
        low = range.lowerBound
        high = range.upperBound
        start = data.start
        end = data.end
        self.compact = compact
        self.timeAxis = timeAxis
        if compact {
            ticks = [low, high]
            // Keep utilization, VRAM (including its unit) and sensor plots aligned.
            left = 52
            return
        }
        let step = (high - low) / intervals
        let magnitude = pow(10.0, floor(log10(step)))
        let tick = ([1.0, 2.0, 2.5, 5.0, 10.0].first { $0 * magnitude >= step } ?? 10) * magnitude
        ticks = Array(stride(from: ceil(low / tick) * tick, through: high + tick * 0.001, by: tick))
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let widest = ticks.map { (Fmt.cores($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        left = max(Self.axisWidth - 4, ceil(widest) + 9)
    }

    func rect(_ size: CGSize) -> CGRect {
        let top: CGFloat = compact ? 7 : 9
        let bottom: CGFloat = compact ? top + (timeAxis ? Self.timeHeight : 0) : Self.axisHeight - top
        return CGRect(x: left, y: top, width: max(1, size.width - left - 4),
                      height: max(1, size.height - top - bottom))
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
        for value in scale.ticks {
            let y = scale.y(value, in: r)
            var grid = Path()
            grid.move(to: CGPoint(x: r.minX,y: y))
            grid.addLine(to: CGPoint(x: r.maxX,y: y))
            ctx.stroke(grid, with: .color(LFGN.line), lineWidth: 0.6)
            let tick: String
            if value > 0 && style.primary.hasSuffix("_mine_gib") { tick = Fmt.vram(value) }
            else if value > 0 && style.primary.hasSuffix("_temp") { tick = Fmt.cores(value) + " °C" }
            else if value > 0 && style.primary.hasSuffix("_watts") { tick = Fmt.cores(value) + " W" }
            else { tick = Fmt.cores(value) }
            let label = Text(tick).font(.system(size: scale.compact ? 11 : 12).monospacedDigit()).foregroundColor(LFGN.label)
            ctx.draw(label, at: CGPoint(x: r.minX-6, y: y), anchor: .trailing)
        }
        if scale.timeAxis {
            Self.timeAxis(&ctx, rect: r, y: r.maxY + 16, start: scale.start, end: scale.end, zh: style.zh)
        }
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
        context.fill(fill, with: .color(color.opacity(scale.compact ? 0.075 : 0.065)))
        let opacity = Double(spikesCount) > rect.width*0.4 ? 0.24 : 0.82
        let stroke = StrokeStyle(lineWidth: scale.compact ? 1.4 : 1.6, lineCap: .round, lineJoin: .round)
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

// Redraw just the crosshair and numeric values when the shared cursor moves.
private struct CursorMarks: View {
    let data: HistoryResponse
    let cursor: TrendCursor
    let scale: TrendScale
    let style: TrendStyle

    var body: some View {
        if let i = cursor.selection(data) {
            Canvas { context, size in
                let rect = scale.rect(size)
                let x = scale.x(data.points[i].ts, in: rect)
                var rule = Path()
                rule.move(to: CGPoint(x: x, y: rect.minY))
                rule.addLine(to: CGPoint(x: x, y: rect.maxY))
                context.stroke(rule, with: .color(LFGN.label), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                func dot(_ key: String, _ color: Color, _ radius: CGFloat) {
                    guard let value = data.series[key]?[i]?.mean else { return }
                    let y = scale.y(value, in: rect)
                    let marker = Path(ellipseIn: CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2))
                    context.fill(marker, with: .color(value < (style.threshold ?? -.infinity) ? LFGN.danger : color))
                }
                if let key = style.secondary { dot(key, LFGN.series, 4) }
                dot(style.primary, style.primaryColor, 3)
            }
        }
    }
}

private struct TrendReading: View {
    let data: HistoryResponse
    let cursor: TrendCursor
    let key: String
    var label: String?
    var color: Color = LFGN.secondary

    var body: some View {
        let index = cursor.readingIndex(data)
        let value = index.flatMap { data.series[key]?[$0] }
        let grouped = index.map { data.points[$0].count != nil } == true
        let vram = key.hasSuffix("_gib") ? value?.vramReading : nil
        let reading = vram?.amount ?? format(value?.mean, grouped: grouped)
        let range = value.flatMap { v -> String? in
            guard grouped, v.low != v.high else { return nil }
            return vram?.limits ?? "[" + Fmt.trend(v.low) + "–" + Fmt.trend(v.high) + "]"
        }
        HStack(spacing: 5) {
            if let label {
                Capsule().fill(color).frame(width: 12, height: 2)
                Text(label).font(.system(size: 12)).foregroundStyle(LFGN.label)
            }
            let number = Text(reading).fontWeight(.semibold).monospacedDigit()
            if let range, cursor.index != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        number
                        Text(range).font(.system(size: 11).monospacedDigit()).foregroundStyle(LFGN.label)
                    }.fixedSize()
                    number
                }
            } else { number }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .help(range.map { reading + " " + $0 } ?? reading)
    }

    private func format(_ value: Double?, grouped: Bool) -> String {
        guard let value else { return "—" }
        if grouped && key.hasSuffix("_gb") { return Fmt.trend(value) + " GiB" }
        if key.hasSuffix("_pct") { return Fmt.pct(value) }
        if key.hasSuffix("_gb") { return Fmt.gib(value) }
        if key.hasSuffix("_temp") { return Fmt.cores(value) + " °C" }
        if key.hasSuffix("_watts") { return Fmt.cores(value) + " W" }
        return Fmt.trend(value)
    }
}

private struct TrendLegend: View {
    let data: HistoryResponse
    let cursor: TrendCursor
    let rows: [(String,String)]
    let disk, zh: Bool

    var body: some View {
        if disk && cursor.index == nil {
            TrendTable(data: data, rows: rows, zh: zh)
        } else {
            VStack(spacing: 5) {
                if disk, let index = cursor.selection(data) {
                    let point = data.points[index]
                    Text(point.first.flatMap { first in point.last.map { Fmt.fullStamp(first) + " – " + Fmt.fullStamp($0) } }
                         ?? Fmt.fullStamp(point.ts))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .font(.system(size: 12).monospacedDigit()).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(rows.indices, id: \.self) { i in
                    HStack(spacing: 6) {
                        Capsule().fill(i == 0 ? LFGN.ink : LFGN.series).frame(width: 12, height: 2)
                        Text(rows[i].0).font(.system(size: 12)).foregroundStyle(LFGN.secondary)
                        Spacer(minLength: 4)
                        TrendReading(data: data, cursor: cursor, key: rows[i].1)
                    }
                }
            }.font(.system(size: 13)).foregroundStyle(LFGN.ink)
        }
    }
}

private struct TrendStats: View {
    let data: HistoryResponse
    let zh: Bool
    let rows: [(String,String)]
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 13))
                .frame(width: 24, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(InteractiveStyle()).foregroundStyle(LFGN.label)
        .help(zh ? "时段统计" : "Range statistics")
        .accessibilityLabel(zh ? "时段统计" : "Range statistics")
        .popover(isPresented: $open) {
            TrendTable(data: data, rows: rows, zh: zh)
                .padding(14).frame(width: rows.contains { $0.1.hasSuffix("_mine_gib") } ? 370 : 333)
        }
    }
}

private struct TrendTable: View {
    let data: HistoryResponse
    let rows: [(String,String)]
    let zh: Bool

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 5) {
            GridRow {
                Color.clear.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                Text(zh ? "最低" : "Min").frame(minWidth: 34, alignment: .trailing)
                Text(zh ? "平均" : "Avg").frame(minWidth: 34, alignment: .trailing)
                Text(zh ? "最高" : "Max").frame(minWidth: 34, alignment: .trailing)
            }.foregroundStyle(LFGN.label)
            ForEach(rows.indices, id: \.self) { i in
                let (title, key) = rows[i]
                GridRow(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        if key.hasSuffix("_mine_gib") {
                            let counts = data.coverage(key)
                            if counts.valid < counts.total {
                                Text("\(counts.valid) / \(counts.total)" + (zh ? " 次采样" : " samples"))
                                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(LFGN.label)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(0..<3, id: \.self) { j in
                        Text(Self.stat(data.stats[key], j, vram: key.hasSuffix("_gib")))
                    }
                }
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(LFGN.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.9)
    }

    private static func stat(_ values: [Double]?, _ index: Int, vram: Bool) -> String {
        guard let values, values.count == 3 else { return "—" }
        return vram ? Fmt.vram(values[index]) : Fmt.trend(values[index])
    }
}
