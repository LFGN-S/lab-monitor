import SwiftUI

struct OverviewView: View {
    let store: MonitorStore
    let width: CGFloat

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StatusBanner(store: store)

                if let snap = store.snapshot {
                    hostSummaryStrip(snap)
                    if !store.isStale && (store.workflowSummary.hasWarning || store.diskAlertActive) {
                        attention
                    }

                    let columns = monitorColumns(width)
                    VStack(spacing: 14) {
                        LazyVGrid(columns: columns, spacing: 14) {
                            resourceLink(store.zh ? "查看 CPU 占用" : "Show CPU usage by process", action: { store.openProcesses() }) { cpuCard(snap.cpu) }
                            resourceLink(store.zh ? "按 RSS 查看进程" : "Show processes by RSS", action: { store.openProcesses(sort: .rss) }) { memoryCard(snap.memory) }
                            if columns.count != 2 { storageLink(snap.disk) }
                        }
                        if columns.count == 2 { storageLink(snap.disk) }
                    }
                    .opacity(store.isStale ? 0.65 : 1)

                    gpuSection(snap.gpus ?? [])
                        .opacity(store.isStale ? 0.65 : 1)

                } else if store.isConnecting {
                    loadingPlaceholder
                }
            }
            .padding(20)
        }
    }

    // MARK: - Host Strip

    private func hostSummaryStrip(_ snap: Snapshot) -> some View {
        let zh = store.zh
        let loadText = snap.loadAvg.map { String(format: "%.2f", $0) }.joined(separator: " / ")
        let layout = width < 710 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(zh ? "资源概览" : "Resource Overview")
                .font(.system(size: 23, weight: .regular, design: .serif))
                .foregroundStyle(LFGN.ink)

            if width >= 710 { Spacer(minLength: 8) }

            HStack(spacing: width < 540 ? 10 : 16) {
                Text("\(zh ? "更新于" : "Updated") \(Fmt.stamp(snap.timestamp))")
                Text("\(zh ? "负载" : "Load") \(loadText)")
                Text("\(zh ? "运行" : "Uptime") \(Fmt.duration(snap.uptimeS, zh: zh))")
            }
            .font(.system(size: 12).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.9)
            .foregroundStyle(LFGN.secondary)
        }
    }

    // MARK: - Resource cards

    private func resourceCard<Stats: View>(
        _ title: String, summary: String, value: String, unit: String,
        segments: [BarSegment], metric: KeyPath<HistoryPoint, Double?>, capacity: Double?,
        alert: Bool = false, @ViewBuilder stats: () -> Stats
    ) -> some View {
        let details = stats()
        return NativeCard(accentBorder: alert ? LFGN.danger.opacity(0.6) : nil, fillHeight: true) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(title)
                    Spacer(minLength: 0)
                    Text(summary).font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(alert ? LFGN.danger : LFGN.secondary).fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(value).font(.system(size: 28, weight: .medium).monospacedDigit())
                        .foregroundStyle(alert ? LFGN.danger : LFGN.ink)
                    Text(unit).font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.label)
                }.lineLimit(1).minimumScaleFactor(0.85)
                SegmentedResourceBar(segments: segments)
                HStack(spacing: 8) {
                    MiniSparkline(points: store.sparklineHistory, extractor: { $0[keyPath: metric] },
                                  end: max(store.snapshot?.timestamp ?? 0, store.sparklineHistory.last?.ts ?? 0),
                                  capacity: capacity, threshold: capacity == nil ? store.diskThreshold : nil)
                    Text(store.zh ? "6 小时" : "6h")
                        .font(.system(size: 12)).foregroundStyle(LFGN.muted).fixedSize()
                }
                HStack(alignment: .top, spacing: 4) { details }
            }
            .foregroundStyle(LFGN.ink)
        }
    }

    private func cpuCard(_ cpu: CPUMetrics) -> some View {
        let zh = store.zh
        let total = max(1, Double(cpu.totalCores))
        let pct = (cpu.estimated == true ? (zh ? "估算 " : "Estimate ") : "") + Fmt.pct(cpu.effectiveBusyPct)
        return resourceCard("CPU", summary: pct, value: Fmt.cores(cpu.usedCores),
                            unit: "/ \(cpu.totalCores) \(zh ? "核" : "cores")",
                            segments: [BarSegment(fraction: cpu.mineCores/total, color: LFGN.ink),
                                       BarSegment(fraction: cpu.othersCores/total, color: LFGN.controlLine)],
                            metric: \.totalUsedCores, capacity: total) {
            MicroStat(label: zh ? "我的" : "Mine", value: Fmt.cores(cpu.mineCores), swatchColor: LFGN.ink)
            Spacer(minLength: 0)
            MicroStat(label: zh ? "其他及系统" : "Other + sys", value: Fmt.cores(cpu.othersCores), swatchColor: LFGN.controlLine)
            Spacer(minLength: 0)
            MicroStat(label: zh ? "空闲" : "Idle", value: Fmt.cores(cpu.idleCores), swatchColor: LFGN.line, swatchOutlined: true)
            Spacer(minLength: 0)
            MicroStat(label: zh ? "I/O 等待" : "I/O wait", value: Fmt.pct(cpu.iowaitPct),
                      alignment: .trailing, valueColor: LFGN.label)
        }
    }

    private func memoryCard(_ mem: MemoryMetrics) -> some View {
        let zh = store.zh
        let total = max(1, mem.totalGb)
        return resourceCard(zh ? "内存" : "Memory", summary: Fmt.pct(mem.usedPct),
                            value: Fmt.gib(mem.effectiveUsedGb), unit: "/ \(Fmt.gib(mem.totalGb))",
                            segments: [BarSegment(fraction: mem.effectiveUsedGb / total, color: LFGN.series)],
                            metric: \.memUsedGb, capacity: total) {
            MicroStat(label: zh ? "我的 RSS" : "My RSS", value: Fmt.gib(mem.mineGb))
                .help(zh ? "各进程的 RSS 可能重复计算共享内存。" : "Process RSS may count shared pages more than once.")
            Spacer(minLength: 0)
            MicroStat(label: zh ? "可用" : "Available", value: Fmt.gib(mem.freeGb))
            Spacer(minLength: 0)
            MicroStat(label: "Swap", value: Fmt.gib(mem.swapUsed), alignment: .trailing, valueColor: LFGN.label)
                .help("\(Fmt.gib(mem.swapUsed)) / \(Fmt.gib(mem.swapTotal))")
        }
    }

    @ViewBuilder private func storageCard(_ disk: DiskMetrics) -> some View {
        let zh = store.zh
        if disk.available == false {
            NativeCard(fillHeight: true) {
                Label(disk.unavailable(zh), systemImage: "internaldrive").foregroundStyle(LFGN.danger)
            }
        } else {
            let used = String(format: "%.2f%%", disk.usedPct) + (zh ? " 已用" : " used")
            resourceCard("\(zh ? "存储" : "Storage") (\(disk.mount))",
                         summary: disk.alert ? (zh ? "剩余空间紧张" : "Low free space") : used,
                         value: Fmt.gib(disk.freeGb), unit: zh ? "剩余" : "Free",
                         segments: [BarSegment(fraction: disk.usedPct / 100, color: disk.alert ? LFGN.danger : LFGN.controlLine)],
                         metric: \.diskFreeGb, capacity: nil, alert: disk.alert) {
                MicroStat(label: zh ? "总容量" : "Total", value: Fmt.gib(disk.totalGb)).help(used)
                Spacer(minLength: 0)
                DiskChange(disk: disk, hours: 1, zh: zh, alignment: .leading)
                Spacer(minLength: 0)
                DiskChange(disk: disk, hours: 24, zh: zh)
            }
        }
    }

    // MARK: - GPU Section

    private func gpuSection(_ gpus: [GPUMetrics]) -> some View {
        let zh = store.zh
        return VStack(alignment: .leading, spacing: 10) {
            if let issue = gpuIssue(store.snapshot?.gpuStatus, zh) {
                NativeCard(padding: 14) {
                    Text(issue)
                        .font(.system(size: 13))
                        .foregroundStyle(LFGN.label)
                }
            } else if gpus.count > 4 {
                NativeCard(padding: 14) {
                    VStack(spacing: 9) {
                        ForEach(gpus) { gpu in
                            if gpu.id != gpus.first?.id { Divider() }
                            Button { store.openProcesses(gpu: gpu.uuid, sort: .vram) } label: {
                                HStack(spacing: 12) {
                                    Text("GPU \(gpu.index)").fontWeight(.semibold)
                                    if width > 640 {
                                        Text(gpu.shortName).foregroundStyle(LFGN.label).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Text(Fmt.pct(gpu.utilPct))
                                        gpuMeter(gpu.utilPct, slot: gpu.index)
                                    }.frame(width: 54, alignment: .trailing)
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Text("\(Fmt.mib(gpu.usedMib)) / \(Fmt.mib(gpu.totalMib))")
                                        gpuMeter(gpu.vramPct, slot: gpu.index)
                                    }.frame(width: 164, alignment: .trailing)
                                    if width > 410 {
                                        Text(gpu.tempC.map { "\(Int($0.rounded())) °C" } ?? "—")
                                            .frame(width: 52, alignment: .trailing)
                                    }
                                    if width > 540 {
                                        Text(gpu.watts.map { "\(Int($0.rounded())) W" } ?? "—")
                                            .frame(width: 62, alignment: .trailing)
                                    }
                                    if width > 740 { gpuCount(gpu).frame(width: zh ? 127 : 158, alignment: .trailing) }
                                    else { Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(LFGN.label) }
                                }.font(.system(size: 13).monospacedDigit()).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            } else if !gpus.isEmpty {
                LazyVGrid(columns: monitorColumns(width, limit: 2), spacing: 14) {
                    ForEach(gpus) { gpu in
                        resourceLink(zh ? "查看此卡的全机计算进程" : "Show visible processes on this GPU",
                                     action: { store.openProcesses(gpu: gpu.uuid, sort: .vram) }) {
                            gpuCard(gpu)
                        }
                    }
                }
            }
        }
    }

    private func gpuMeter(_ percent: Double?, slot: Int) -> some View {
        SegmentedResourceBar(segments: [BarSegment(fraction: min(1, (percent ?? 0) / 100),
                                                   color: LFGN.gpu(slot))], height: 5)
            .opacity(percent == nil ? 0 : 1)
    }

    private func gpuCard(_ gpu: GPUMetrics) -> some View {
        let zh = store.zh

        return NativeCard(padding: 14, fillHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("GPU \(gpu.index)").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text(gpu.shortName.replacingOccurrences(of: " Generation", with: ""))
                        .font(.system(size: 13)).foregroundStyle(LFGN.label).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.pct(gpu.utilPct))
                    Spacer()
                    Text(Fmt.mib(gpu.usedMib))
                    Text("/ \(Fmt.mib(gpu.totalMib))").font(.system(size: 13)).foregroundStyle(LFGN.label)
                }.font(.system(size: 20, weight: .medium).monospacedDigit())
                HStack {
                    Text(zh ? "利用率" : "Utilization")
                    Spacer()
                    Text(zh ? "显存" : "VRAM")
                }.font(.system(size: 12)).foregroundStyle(LFGN.label)
                HStack(spacing: 20) {
                    gpuMeter(gpu.utilPct, slot: gpu.index)
                    gpuMeter(gpu.vramPct, slot: gpu.index)
                }
                HStack {
                    Text(gpu.tempC.map { "\(Int($0.rounded())) °C" } ?? "—")
                    let watts = gpu.watts.map { "\(Int($0.rounded())) W" } ?? "—"
                    Text(watts + (gpu.limitW.map { " / \(Int($0.rounded())) W" } ?? "")).lineLimit(1)
                    Spacer(minLength: 0)
                    gpuCount(gpu).fixedSize()
                }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.secondary)
            }
        }
    }

    private func resourceLink<Content: View>(_ hint: String, action: @escaping () -> Void,
                                              @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) { content().contentShape(Rectangle()) }
            .buttonStyle(.plain).help(hint).accessibilityHint(hint)
    }

    private func storageLink(_ disk: DiskMetrics) -> some View {
        resourceLink(store.zh ? "查看存储分析" : "Show storage", action: { store.selectedSection = .storage }) {
            storageCard(disk)
        }
    }

    private func gpuCount(_ gpu: GPUMetrics) -> some View {
        let label: String
        if let count = gpu.processCount {
            label = store.zh ? "\(count) 个计算进程" : "\(count) compute \(count == 1 ? "process" : "processes")"
        } else {
            label = store.zh ? "计算进程信息不可用" : "Process list unavailable"
        }
        return HStack(spacing: 4) {
            Text(label)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(LFGN.series)
    }

    private var attention: some View {
        let zh = store.zh
        let summary = store.workflowSummary
        let layout = width < 570 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
                                 : AnyLayout(HStackLayout(spacing: 20))
        return NativeCard(padding: 10) {
            layout {
                if summary.hasWarning {
                    ForEach(["error", "stalled"], id: \.self) { status in
                        if let wf = store.snapshot?.workflows?.first(where: { $0.status == status }) {
                            Button { store.openWorkflow(wf.id) } label: {
                                let count = status == "error" ? summary.errors : summary.stalled
                                let label = status == "error"
                                    ? (zh ? "\(count) 个工作流有报错" : "\(count) \(count == 1 ? "workflow" : "workflows") with errors")
                                    : (zh ? "\(count) 个疑似停滞" : "\(count) possibly stalled")
                                Label(label + "  ›", systemImage: status == "error" ? "exclamationmark.triangle" : "clock")
                            }.foregroundStyle(LFGN.warning)
                        }
                    }
                }
                if store.diskAlertActive {
                    Button { store.selectedSection = .storage } label: {
                        Label(zh ? "存储空间不足  ›" : "Low disk space  ›", systemImage: "internaldrive")
                    }.foregroundStyle(LFGN.danger)
                }
            }.buttonStyle(.plain).font(.system(size: 13, weight: .medium))
        }
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text(store.zh ? "正在连接服务器…" : "Connecting to server…")
                .font(.system(size: 13))
                .foregroundStyle(LFGN.label)
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }
}
