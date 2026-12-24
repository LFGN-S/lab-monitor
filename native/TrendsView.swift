import SwiftUI
import Charts

struct TrendsView: View {
    let store: MonitorStore
    let width: CGFloat
    @State private var selectedDate: Date? = nil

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
        let interval = Double(store.state?.demo == true ? 600 : (store.state?.intervalS ?? 60))
        let maxSnap = max(interval * 3.0, Double(store.selectedRange.rawValue) * 36.0)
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

                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(zh ? "历史趋势" : "Resource Trends")
                            .font(.system(size: 23, weight: .regular, design: .serif))
                            .foregroundStyle(LFGN.ink)
                    }
                    Spacer()
                    MonitorPicker(selection: Bindable(store).selectedRange,
                                  options: HistoryRange.allCases.map { ($0, $0.label(zh: zh)) })
                }
                .onChange(of: store.selectedRange) { selectedDate = nil }

                if let err = store.historyError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(LFGN.danger)
                }

                let columns = monitorColumns(width)
                LazyVGrid(columns: columns, spacing: 14) {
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

                LazyVGrid(columns: monitorColumns(width, limit: 2), spacing: 14) {
                    DualSeriesChartCard(
                        title: zh ? "GPU 利用率（%）" : "GPU usage (%)",
                        points: store.history, domain: domain,
                        selectedPoint: selectedPoint,
                        selectedDate: $selectedDate,
                        primaryLabel: "GPU 0",
                        primaryColor: LFGN.ink,
                        primaryExtractor: { $0.gpu0Pct },
                        primaryStats: store.historyStats["gpu0_pct"],
                        secondaryLabel: "GPU 1",
                        secondaryColor: LFGN.series,
                        secondaryExtractor: { $0.gpu1Pct },
                        secondaryStats: store.historyStats["gpu1_pct"],
                        secondaryDashed: true,
                        yMaxFloor: 100,
                        formatValue: { Fmt.pct($0) },
                        zh: zh
                    )

                    DualSeriesChartCard(
                        title: zh ? "显存（GiB）" : "VRAM (GiB)",
                        points: store.history, domain: domain,
                        selectedPoint: selectedPoint,
                        selectedDate: $selectedDate,
                        primaryLabel: "GPU 0",
                        primaryColor: LFGN.ink,
                        primaryExtractor: { $0.gpu0Gib },
                        primaryStats: store.historyStats["gpu0_gib"],
                        secondaryLabel: "GPU 1",
                        secondaryColor: LFGN.series,
                        secondaryExtractor: { $0.gpu1Gib },
                        secondaryStats: store.historyStats["gpu1_gib"],
                        secondaryDashed: true,
                        yMaxFloor: ceil(vramCap),
                        formatValue: { val in
                            guard let val else { return "—" }
                            return val > 0 && val < 1 ? "\(Fmt.cores(val * 1024)) MiB" : Fmt.gib(val)
                        },
                        zh: zh
                    )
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

        NativeCard(padding: 14, fillHeight: true) {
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

                    statsFooter
                } else {
                    Text(zh ? "正在积累采样…" : "Collecting samples…")
                        .font(.system(size: 12))
                        .foregroundStyle(LFGN.label)
                        .frame(maxWidth: .infinity, minHeight: 165)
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
