import SwiftUI
import Charts

struct TrendsView: View {
    let store: MonitorStore
    let width: CGFloat
    @State private var selectedDate: Date? = nil

    @State private var selectedPair = 0

    private var gpuIDs: [String] {
        store.cards.keys.sorted { (store.cards[$0]!, $0) < (store.cards[$1]!, $1) }
    }

    private func label(_ id: String) -> String {
        let index = store.cards[id] ?? 0
        let repeated = store.cards.values.filter { $0 == index }.count > 1
        return "GPU \(index)" + (repeated ? " · \(id.suffix(4))" : "")
    }

    private func gpuChart(_ ids: [String], vram: Bool, capacity: Double) -> some View {
        let zh = store.zh
        let first = ids[0], second = ids.dropFirst().first
        let suffix = vram ? "_gib" : "_pct"
        let value: (String, HistoryPoint) -> Double? = { id, point in
            vram ? point.devices[id]?.gib : point.devices[id]?.pct
        }
        let other: ((HistoryPoint) -> Double?)? = second.map { id in { point in value(id, point) } }
        return DualSeriesChartCard(
            title: vram ? (zh ? "显存（GiB）" : "VRAM (GiB)") : (zh ? "GPU 利用率（%）" : "GPU usage (%)"),
            points: store.history, domain: domain, selectedPoint: selectedPoint, selectedDate: $selectedDate,
            primaryLabel: label(first), primaryColor: LFGN.ink, primaryExtractor: { value(first, $0) },
            primaryStats: store.historyStats[first + suffix],
            secondaryLabel: second.map(label), secondaryColor: LFGN.series, secondaryExtractor: other,
            secondaryStats: second.flatMap { store.historyStats[$0 + suffix] }, secondaryDashed: true,
            yMaxFloor: vram ? ceil(capacity) : 100,
            formatValue: { vram ? Fmt.mib($0.map { $0 * 1024 }) : Fmt.pct($0) }, zh: zh)
    }

    private var domain: ClosedRange<Date> {
        store.historyEnd.addingTimeInterval(-Double(store.selectedRange.rawValue) * 3600)...store.historyEnd
    }

    private var selectedPoint: HistoryPoint? {
        guard let selectedDate, !store.history.isEmpty else { return nil }
        let target = selectedDate.timeIntervalSince1970
        let pts = store.history
        var lo = 0
        var hi = pts.count - 1
        while lo < hi {
            let mid = (lo + hi) >> 1
            if pts[mid].ts < target { lo = mid + 1 } else { hi = mid }
        }
        let best: Int
        if lo > 0 && abs(pts[lo - 1].ts - target) < abs(pts[lo].ts - target) {
            best = lo - 1
        } else {
            best = lo
        }
        let interval = Double(pts[best].interval ?? store.state?.intervalS ?? 60)
        if lo > 0 && pts[lo].gap == true && target < pts[lo].ts - interval && target > pts[lo-1].ts + interval {
            return nil
        }
        let maxSnap = max(interval * 1.5, Double(store.selectedRange.rawValue) * 10.0)
        return abs(pts[best].ts - target) <= maxSnap ? pts[best] : nil
    }

    private var diskChart: some View {
        let zh = store.zh
        return DualSeriesChartCard(
            title: zh ? "剩余空间（GiB）" : "Disk free (GiB)",
            points: store.history, domain: domain,
            selectedPoint: selectedPoint,
            selectedDate: $selectedDate,
            primaryLabel: zh ? "剩余" : "Free",
            primaryColor: store.diskAlertActive ? LFGN.danger : LFGN.ink,
            primaryExtractor: { $0.diskFreeGb },
            primaryStats: store.historyStats["disk_free_gb"],
            secondaryLabel: nil,
            secondaryColor: .clear,
            secondaryExtractor: nil,
            secondaryStats: nil,
            yMaxFloor: 0,
            autoMinY: true,
            formatValue: { Fmt.gib($0) },
            zh: zh
        )
    }

    var body: some View {
        let zh = store.zh
        let snap = store.snapshot
        let vramCap = max(0, (snap?.gpus ?? []).compactMap(\.totalMib).max() ?? 0) / 1024.0

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StatusBanner(store: store)

                let heading = width < 475 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
                heading {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(zh ? "历史趋势" : "Resource Trends")
                            .font(.system(size: 23, weight: .regular, design: .serif))
                            .foregroundStyle(LFGN.ink)
                    }
                    if width >= 475 { Spacer() }
                    MonitorPicker(selection: Bindable(store).selectedRange,
                                  options: store.ranges.map { ($0, $0.label(zh: zh)) })
                }
                .onChange(of: store.selectedRange) { selectedDate = nil; selectedPair = 0 }
                .onChange(of: gpuIDs.count) { _, count in
                    selectedPair = min(selectedPair, max(0, count - 1) / 2)
                }

                if let err = store.historyError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(LFGN.danger)
                }

                let columns = monitorColumns(width)
                let row = columns.count == 1 ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                row {
                    DualSeriesChartCard(
                        title: zh ? "CPU（核）" : "CPU (cores)",
                        points: store.history, domain: domain,
                        selectedPoint: selectedPoint,
                        selectedDate: $selectedDate,
                        primaryLabel: zh ? "我的" : "Mine",
                        primaryColor: LFGN.ink,
                        primaryExtractor: { $0.mineCores },
                        primaryStats: store.historyStats["mine_cores"],
                        secondaryLabel: zh ? "总占用" : "Total",
                        secondaryColor: LFGN.series,
                        secondaryExtractor: { $0.totalUsedCores },
                        secondaryStats: store.historyStats["total_used_cores"],
                        yMaxFloor: Double(snap?.cpu.totalCores ?? 0),
                        formatValue: { Fmt.cores($0) },
                        zh: zh
                    )

                    DualSeriesChartCard(
                        title: zh ? "内存（GiB）" : "Memory (GiB)",
                        points: store.history, domain: domain,
                        selectedPoint: selectedPoint,
                        selectedDate: $selectedDate,
                        primaryLabel: zh ? "我的 RSS" : "My RSS",
                        primaryColor: LFGN.ink,
                        primaryExtractor: { $0.memMineGb },
                        primaryStats: store.historyStats["mem_mine_gb"],
                        secondaryLabel: zh ? "总占用" : "Total",
                        secondaryColor: LFGN.series,
                        secondaryExtractor: { $0.memUsedGb },
                        secondaryStats: store.historyStats["mem_used_gb"],
                        yMaxFloor: snap?.memory.totalGb ?? 0,
                        formatValue: { Fmt.gib($0) },
                        zh: zh
                    )

                    if columns.count != 2 { diskChart }
                }
                if columns.count == 2 { diskChart }

                if let issue = gpuIssue(snap?.gpuStatus, zh) {
                    Text(issue).foregroundStyle(LFGN.danger)
                }
                let ids = gpuIDs
                if !ids.isEmpty {
                    let pair = min(selectedPair, (ids.count - 1) / 2)
                    if ids.count > 2 {
                        Picker(zh ? "显卡组" : "Compare", selection: Binding(get: { pair }, set: { selectedPair = $0 })) {
                            ForEach(0..<((ids.count + 1) / 2), id: \.self) { index in
                                Text(ids.dropFirst(index * 2).prefix(2).map(label).joined(separator: "  /  ")).tag(index)
                            }
                        }.fixedSize()
                    }
                    let group = Array(ids.dropFirst(pair * 2).prefix(2))
                    row {
                        gpuChart(group, vram: false, capacity: 100)
                        gpuChart(group, vram: true, capacity: vramCap)
                    }
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Reusable Swift Chart Card (LFGN Two-Tone Ink + Gold)

private struct ChartSegmentPoint: Identifiable {
    let id: String
    let seriesKey: String
    let date: Date
    let value: Double
}

private struct DualSeriesChartCard: View {
    let title: String
    let points: [HistoryPoint]
    let domain: ClosedRange<Date>
    let selectedPoint: HistoryPoint?
    @Binding var selectedDate: Date?

    let primaryLabel: String
    let primaryColor: Color
    let primaryExtractor: (HistoryPoint) -> Double?
    let primaryStats: [Double]?

    let secondaryLabel: String?
    let secondaryColor: Color
    let secondaryExtractor: ((HistoryPoint) -> Double?)?
    let secondaryStats: [Double]?
    var secondaryDashed: Bool = false

    let yMaxFloor: Double
    var autoMinY: Bool = false
    let formatValue: (Double?) -> String
    let zh: Bool

    private func buildSegments(extractor: (HistoryPoint) -> Double?, prefix: String) -> [ChartSegmentPoint] {
        var out: [ChartSegmentPoint] = []
        var seg = 0
        var prevMissing = false
        for p in points {
            guard let v = extractor(p), v.isFinite else {
                prevMissing = true
                continue
            }
            if prevMissing || p.gap == true {
                seg += 1
                prevMissing = false
            }
            out.append(ChartSegmentPoint(id: "\(prefix)-\(seg)-\(p.ts)", seriesKey: "\(prefix)-\(seg)", date: p.date, value: v))
        }
        return out
    }

    var body: some View {
        let primaryData = buildSegments(extractor: primaryExtractor, prefix: "p")
        let secondaryData = secondaryExtractor.map { buildSegments(extractor: $0, prefix: "s") } ?? []
        let allValues = primaryData.map(\.value) + secondaryData.map(\.value)
        let hasData = !allValues.isEmpty

        let lo: Double = {
            guard autoMinY, let mn = allValues.min() else { return 0 }
            return max(0, floor(mn - max(1, (allValues.max() ?? mn) - mn) * 0.1))
        }()
        let hi: Double = max(lo + 1, yMaxFloor, ceil((allValues.max() ?? 1) * 1.05))

        NativeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LFGN.ink)
                    Spacer()
                    if let point = selectedPoint {
                        Text(Fmt.stamp(point.ts)).lineLimit(1).font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(LFGN.secondary)
                    }
                }

                if hasData {
                    Chart {
                        if secondaryData.count == 1, let pt = secondaryData.first {
                            PointMark(x: .value("Time", pt.date), y: .value("Value", pt.value))
                                .foregroundStyle(secondaryColor)
                        }
                        if primaryData.count == 1, let pt = primaryData.first {
                            PointMark(x: .value("Time", pt.date), y: .value("Value", pt.value))
                                .foregroundStyle(primaryColor)
                        }
                        ForEach(secondaryData) { pt in
                            AreaMark(
                                x: .value("Time", pt.date),
                                yStart: .value("Base", lo),
                                yEnd: .value("Value", pt.value),
                                series: .value("Series", pt.seriesKey)
                            )
                            .foregroundStyle(secondaryColor.opacity(0.09))

                            LineMark(
                                x: .value("Time", pt.date),
                                y: .value("Value", pt.value),
                                series: .value("Series", pt.seriesKey)
                            )
                            .foregroundStyle(secondaryColor)
                            .lineStyle(
                                secondaryDashed
                                    ? StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 3])
                                    : StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round)
                            )
                        }

                        ForEach(primaryData) { pt in
                            AreaMark(
                                x: .value("Time", pt.date),
                                yStart: .value("Base", lo),
                                yEnd: .value("Value", pt.value),
                                series: .value("Series", pt.seriesKey)
                            )
                            .foregroundStyle(primaryColor.opacity(0.07))

                            LineMark(
                                x: .value("Time", pt.date),
                                y: .value("Value", pt.value),
                                series: .value("Series", pt.seriesKey)
                            )
                            .foregroundStyle(primaryColor)
                            .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        }

                        if let sel = selectedPoint {
                            RuleMark(x: .value("Selected", sel.date))
                                .foregroundStyle(LFGN.label)
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                            if let v = secondaryExtractor?(sel), v.isFinite {
                                PointMark(x: .value("Time", sel.date), y: .value("Value", v))
                                    .foregroundStyle(secondaryColor)
                                    .symbolSize(34)
                            }
                            if let v = primaryExtractor(sel), v.isFinite {
                                PointMark(x: .value("Time", sel.date), y: .value("Value", v))
                                    .foregroundStyle(primaryColor)
                                    .symbolSize(38)
                            }
                        }
                    }
                    .chartXScale(domain: domain)
                    .chartYScale(domain: lo...hi)
                    .chartLegend(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                                .foregroundStyle(LFGN.line)
                            AxisValueLabel {
                                if let num = value.as(Double.self) {
                                    Text(Fmt.cores(num))
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(LFGN.label)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { value in
                            AxisValueLabel {
                                if let date = value.as(Date.self) {
                                    Text(domain.upperBound.timeIntervalSince(domain.lowerBound) > 86400 ? date.formatted(.dateTime.month(.twoDigits).day(.twoDigits)) : Fmt.shortClock(date))
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(LFGN.label)
                                }
                            }
                        }
                    }
                    .chartOverlay { proxy in
                        GeometryReader { geo in
                            Rectangle()
                                .fill(.clear)
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        if let plotFrame = proxy.plotFrame {
                                            let origin = geo[plotFrame].origin
                                            let x = loc.x - origin.x
                                            if let date: Date = proxy.value(atX: x) {
                                                selectedDate = date
                                            }
                                        }
                                    case .ended:
                                        selectedDate = nil
                                    }
                                }
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { val in
                                            if let plotFrame = proxy.plotFrame {
                                                let origin = geo[plotFrame].origin
                                                let x = val.location.x - origin.x
                                                if let date: Date = proxy.value(atX: x) {
                                                    selectedDate = date
                                                }
                                            }
                                        }
                                        .onEnded { _ in
                                            selectedDate = nil
                                        }
                                )
                        }
                    }
                    .frame(height: 165)

                    statsFooter.frame(minHeight: 55, alignment: .top)
                } else {
                    Text(zh ? "正在积累采样…" : "Collecting samples…")
                        .font(.system(size: 12))
                        .foregroundStyle(LFGN.label)
                        .frame(maxWidth: .infinity, minHeight: 230)
                }
            }
        }
    }

    private var statsFooter: some View {
        Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 5) {
            GridRow {
                Color.clear.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                if selectedPoint != nil {
                    Text(zh ? "采样值" : "Reading")
                } else {
                    Text(zh ? "最低" : "Min")
                    Text(zh ? "平均" : "Avg")
                    Text(zh ? "最高" : "Max")
                }
            }.foregroundStyle(LFGN.label)
            seriesRow(primaryLabel, primaryColor, primaryStats, primaryExtractor, false)
            if let secondaryLabel, let secondaryExtractor {
                seriesRow(secondaryLabel, secondaryColor, secondaryStats, secondaryExtractor, secondaryDashed)
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(LFGN.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.9)
    }

    private func seriesRow(_ label: String, _ color: Color, _ stats: [Double]?,
                           _ extract: (HistoryPoint) -> Double?, _ dashed: Bool) -> some View {
        GridRow {
            HStack(spacing: 5) {
                HStack(spacing: dashed ? 2 : 0) {
                    Rectangle().frame(width: 6)
                    Rectangle().frame(width: 6)
                }.frame(height: 2).foregroundStyle(color)
                Text(label)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let point = selectedPoint {
                Text(formatValue(extract(point)))
            } else {
                ForEach(0..<3, id: \.self) { i in
                    if let stats, stats.count == 3 {
                        let value = stats[i]
                        Text(value > 0 && value < 0.001 ? "<0.001" :
                            value > 0 && value < 0.1 ? String(format: "%.3f", value) : Fmt.cores(value))
                    } else { Text("—") }
                }
            }
        }
    }
}
