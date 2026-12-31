import SwiftUI

struct OverviewView: View {
    let store: MonitorStore
    let width: CGFloat
    private var zh: Bool { store.zh }
    private var inset: CGFloat { min(20, max(14, (width - 850) / 60 + 14)) }
    private var gap: CGFloat { inset - 5 }

    var body: some View {
        StableScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StatusBanner(store: store)

                if let snap = store.snapshot {
                    hostSummaryStrip(snap)
                    let columns = monitorColumns(width)
                    let cards = snap.gpus ?? []
                    VStack(alignment: .leading, spacing: 15) {
                        LazyVGrid(columns: columns, spacing: 14) {
                            trendLink(.cpu, name: "CPU") { cpuCard(snap.cpu) }
                            trendLink(.memory, name: zh ? "内存" : "Memory") { memoryCard(snap.memory) }
                            if columns.count != 2 { storageLink(snap.disk) }
                        }
                        if columns.count == 2 { storageLink(snap.disk) }
                        gpuSection(cards)
                        myTasks(snap)
                    }.opacity(store.isStale ? 0.65 : 1)
                } else if store.isConnecting {
                    loadingPlaceholder
                }
            }
            .frame(maxWidth: 1280)
            .padding(.vertical, 20)
        }
    }

    // MARK: - Host Strip

    private func hostSummaryStrip(_ snap: Snapshot) -> some View {
        let title = Text(zh ? "资源概览" : "Resource Overview")
            .font(.system(size: 23, weight: .regular, design: .serif))
            .foregroundStyle(LFGN.ink)
        let load = snap.loadAvg.map { String(format: "%.2f", $0) }.joined(separator: " / ")
        let updated = reading(zh ? "更新于" : "Updated", Fmt.stamp(snap.timestamp))
        let demand = Button { store.openTrend(.load) } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.xyaxis.line").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LFGN.series).accessibilityHidden(true)
                reading(zh ? "负载" : "Load", load.isEmpty ? "—" : load)
            }
        }.buttonStyle(InteractiveStyle()).help(zh ? "查看负载趋势" : "Show load trends")
        let uptime = reading(zh ? "运行" : "Uptime", Fmt.duration(snap.uptimeS, zh: zh))
        // Choose rows by window width, so a changing digit count cannot move the grid.
        let layout = width < 740 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                 : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            title
            if width >= 740 { Spacer(minLength: 0) }
            if width < 510 {
                HStack(spacing: 16) { updated; uptime }
                demand
            } else {
                HStack(spacing: 18) { updated; demand; uptime }
            }
        }
        .padding(.trailing, LFGN.sectionInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reading(_ label: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(LFGN.label)
            Text(value).foregroundStyle(LFGN.secondary)
        }.font(.system(size: 12).monospacedDigit()).lineLimit(1).fixedSize()
    }

    // MARK: - Resource cards

    private func trendLink<Content: View>(_ target: TrendTarget?, name: String, card: Bool = true,
                                           @ViewBuilder content: () -> Content) -> some View {
        let hint = zh ? "查看\(name)趋势" : "Show \(name) trends"
        return Button { store.openTrend(target) } label: { content() }
            .buttonStyle(InteractiveStyle(card: card))
            .accessibilityHint(hint).help(hint)
    }

    private func resourceCard<Stats: View>(
        _ title: String, value: String, unit: String, total: String,
        split: UsageSplit, personalLabel: String, usageLabel: String? = nil, warning: String? = nil,
        @ViewBuilder stats: () -> Stats
    ) -> some View {
        let usage = usageLabel ?? Fmt.pct(split.used)
        let details = stats()
        return NativeCard(padding: inset, fillHeight: true) {
            VStack(alignment: .leading, spacing: gap) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(title)
                    Spacer(minLength: 0)
                    if let warning {
                        Text(warning).font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(LFGN.danger).fixedSize()
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(value).font(.system(size: 28 + (inset - 14) / 2, weight: .medium).monospacedDigit())
                    Text(unit).font(.system(size: 13)).foregroundStyle(LFGN.label)
                }.lineLimit(1).minimumScaleFactor(0.85)
                HStack(spacing: 10) {
                    CapacityBar(usage: split, personalLabel: personalLabel, zh: zh)
                    Text(usageLabel == nil ? usage : (zh ? "已用 \(usage)" : "\(usage) used"))
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.secondary)
                        .fixedSize().frame(minWidth: 75, alignment: .trailing)
                }
                HStack(alignment: .top, spacing: 4) {
                    MicroStat(label: zh ? "总计" : "Total", value: total)
                    Spacer()
                    details
                }
            }
            .foregroundStyle(LFGN.ink)
        }
    }

    private func cpuCard(_ cpu: CPUMetrics) -> some View {
        let used = Fmt.cores(cpu.usedCores)
        let unit = (zh ? "核已用" : (used == "1" ? "core used" : "cores used")) +
            (cpu.estimated == true ? (zh ? "（估算）" : " (est.)") : "")
        return resourceCard("CPU", value: used, unit: unit,
                            total: Fmt.cpuUsage(Double(cpu.totalCores), zh: zh),
                            split: UsageSplit(usedPercent: cpu.busyPct, personal: cpu.mineCores, total: Double(cpu.totalCores)),
                            personalLabel: zh ? "我的" : "Mine") {
            MicroStat(label: zh ? "我的" : "Mine", value: Fmt.cpuUsage(cpu.mineCores, zh: zh))
            Spacer()
            MicroStat(label: zh ? "I/O 等待" : "I/O wait", value: Fmt.pct(cpu.iowaitPct), alignment: .trailing)
        }
    }

    private func memoryCard(_ mem: MemoryMetrics) -> some View {
        resourceCard(zh ? "内存" : "Memory", value: Fmt.gib(mem.usedGb), unit: zh ? "已用" : "used",
                     total: Fmt.gib(mem.totalGb),
                     split: UsageSplit(usedPercent: mem.usedPct, personal: mem.mineGb, total: mem.totalGb),
                     personalLabel: zh ? "我的 RSS（估算）" : "My RSS (est.)") {
            MicroStat(label: zh ? "我的 RSS" : "My RSS", value: Fmt.gib(mem.mineGb))
                .help(zh ? "各进程的 RSS 可能重复计算共享内存。" : "Process RSS may count shared pages more than once.")
            Spacer()
            MicroStat(label: "Swap", value: Fmt.gib(mem.swapUsed), alignment: .trailing)
                .help("\(Fmt.gib(mem.swapUsed)) / \(Fmt.gib(mem.swapTotal))")
        }
    }

    private func storageLink(_ disk: DiskMetrics) -> some View {
        Button { store.selectedSection = .storage } label: {
            if disk.available == false {
                NativeCard(padding: inset, fillHeight: true) {
                    Label(disk.unavailable(zh), systemImage: "internaldrive").foregroundStyle(LFGN.danger)
                }
            } else {
                resourceCard("\(zh ? "存储" : "Storage") (\(disk.mount))",
                             value: Fmt.gib(disk.freeGb), unit: zh ? "剩余" : "free",
                             total: Fmt.gib(disk.totalGb),
                             split: UsageSplit(usedPercent: disk.usedPct, personal: store.state?.homeUsedGb, total: disk.totalGb),
                             personalLabel: zh ? "主目录（上次扫描）" : "Home (last scan)", usageLabel: disk.usageLabel,
                             warning: disk.alert ? disk.alertDescription(limit: store.diskThreshold, zh: zh) : nil) {
                    DiskChange(disk: disk, hours: 1, zh: zh, alignment: .leading)
                    Spacer()
                    DiskChange(disk: disk, hours: 24, zh: zh)
                }.contentShape(Rectangle())
            }
        }.buttonStyle(InteractiveStyle(card: true)).help(zh ? "查看存储分析" : "Show storage")
    }

    // MARK: - GPU devices

    @ViewBuilder private func gpuSection(_ cards: [GPUMetrics]) -> some View {
        if let issue = gpuIssue(store.snapshot?.gpuStatus, zh) {
            trendLink(nil, name: "GPU") {
                NativeCard(padding: inset) { Text(issue).font(.system(size: 13)).foregroundStyle(LFGN.label) }
            }
        } else if cards.count > 2 {
            GPUQuickStats.grid(count: cards.count, width: width, zh: zh) { tile in
                ForEach(cards) { gpu in
                    trendLink(gpu.uuid.map(TrendTarget.gpu), name: "GPU \(gpu.index)", card: tile) {
                        GPUQuickStats(title: "GPU \(gpu.index)", utilization: gpu.utilPct, used: gpu.usedMib,
                                      total: gpu.totalMib, mine: gpu.mineMib, temperature: gpu.tempC,
                                      tile: tile, selected: false, zh: zh)
                    }
                }
            }
        } else if !cards.isEmpty {
            LazyVGrid(columns: monitorColumns(width, limit: width < 720 ? 1 : min(2, cards.count)), spacing: 14) {
                ForEach(cards) { gpu in
                    trendLink(gpu.uuid.map(TrendTarget.gpu), name: "GPU \(gpu.index)") { gpuCard(gpu) }
                }
            }
        }
    }

    private func memoryReading(_ gpu: GPUMetrics) -> String {
        "\(Fmt.mib(gpu.usedMib)) / \(Fmt.mib(gpu.totalMib))"
    }

    private func sensors(_ gpu: GPUMetrics) -> String {
        let temp = gpu.tempC.map { "\(Int($0.rounded())) °C" } ?? "—"
        let watts = gpu.watts.map { "\(Int($0.rounded()))" } ?? "—"
        return temp + " · " + watts + (gpu.limitW.map { " / \(Int($0.rounded()))" } ?? "") + " W"
    }

    private func gpuCard(_ gpu: GPUMetrics) -> some View {
        NativeCard(padding: inset, fillHeight: true) {
            VStack(alignment: .leading, spacing: gap + 1) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("GPU \(gpu.index)").font(.system(size: 14, weight: .semibold)).fixedSize()
                    Text(gpu.shortName.replacingOccurrences(of: " Generation", with: ""))
                        .foregroundStyle(LFGN.label).lineLimit(1).help(gpu.name)
                    Spacer(minLength: 0)
                    Text(sensors(gpu)).foregroundStyle(LFGN.label).fixedSize()
                }
                gauge(zh ? "利用率" : "Utilization", Fmt.pct(gpu.utilPct)) {
                    ResourceBar(percent: gpu.utilPct ?? 0, color: LFGN.secondary, height: 5)
                        .opacity(gpu.utilPct == nil ? 0 : 1)
                }
                gauge(zh ? "显存" : "VRAM", memoryReading(gpu)) {
                    VRAMBar(used: gpu.usedMib, total: gpu.totalMib, mine: gpu.mineMib, zh: zh)
                }
                Divider()
                ownership(gpu)
            }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.ink)
        }
    }

    private func gauge<Bar: View>(_ title: String, _ reading: String, @ViewBuilder bar: () -> Bar) -> some View {
        HStack(spacing: 9) {
            Text(title).foregroundStyle(LFGN.label).frame(width: zh ? 38 : 59, alignment: .leading)
            bar().frame(height: 5)
            Text(reading).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.85)
                .frame(width: 116, alignment: .trailing)
        }
    }

    private func ownership(_ gpu: GPUMetrics) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(zh ? "可归属显存" : "Compute VRAM").foregroundStyle(LFGN.label).fixedSize()
            Spacer(minLength: 0)
            if let owners = gpu.owners {
                if owners.isEmpty {
                    Text(zh ? "未见计算进程" : "No visible compute processes").foregroundStyle(LFGN.label)
                } else {
                    let labels = owners.map { item in
                        let mine = item.user != nil && item.user == store.snapshot?.user
                        let name = mine ? (zh ? "我" : "Me") : item.user ?? (zh ? "归属未知" : "Unknown owner")
                        return Text("\(name) \(Fmt.mib(item.mib))")
                            .fontWeight(mine ? .semibold : .regular)
                    }
                    labels.dropFirst().reduce(labels[0]) { $0 + Text("  ·  ") + $1 }
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(zh ? "进程信息不可用" : "Process list unavailable").foregroundStyle(LFGN.label)
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .help(zh ? "按可见计算进程统计，可能与整卡显存读数不同。" :
                   "Visible compute processes only. Their memory may differ from the device reading.")
    }

    // MARK: - Current work

    private func idleTasks(_ snap: Snapshot) -> some View {
        NativeCard(padding: inset) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "checkmark.circle").foregroundStyle(LFGN.muted)
                VStack(alignment: .leading, spacing: 5) {
                    Text(zh ? "暂无活跃任务" : "No active tasks")
                        .fontWeight(.medium).foregroundStyle(LFGN.secondary)
                    if let row = store.lastCompleted, let ended = row.ended, ended > 0, ended <= snap.timestamp {
                        let age = snap.timestamp - ended
                        HStack(spacing: 6) {
                            Text(zh ? "最近完成 ·" : "Last completed ·").fixedSize()
                            Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                            Text("·").fixedSize()
                            Text(age < 86400 ? Fmt.ago(age, zh: zh) : Fmt.fullStamp(ended))
                                .fixedSize().help(row.endLabel(zh))
                        }
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
                    }
                }
            }.font(.system(size: 13))
        }
    }

    // Both sections use the same trailing columns, including when readings change.
    private let taskInset: CGFloat = 14
    private var progressWidth: CGFloat { width < 840 ? 165 : min(210, width * 0.20) }
    private var statusWidth: CGFloat { zh ? 112 : 138 }

    private func taskMetrics(elapsed: String?, count: String?, cpu: Double?, rss: Double?) -> some View {
        Group {
            Text(elapsed ?? (zh ? "耗时" : "Elapsed")).frame(width: 74, alignment: .trailing)
            if let count { Text(count).frame(width: 74, alignment: .trailing) }
            Text(cpu == nil ? (zh ? "CPU（核）" : "CPU (cores)") : Fmt.cores(cpu))
                .frame(width: 82, alignment: .trailing)
            Text(rss == nil ? "RSS" : Fmt.rss(rss)).frame(width: 82, alignment: .trailing)
        }
    }

    private func workflowPreview(_ wf: WorkflowInfo?) -> some View {
        let compact = width < 840
        let elapsed = Fmt.duration(wf?.elapsedS, zh: zh, compact: true)
        let memory = Fmt.rss(wf?.rssGb)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(wf?.name ?? (zh ? "工作流" : "Workflow"))
                    .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    .help(wf?.name ?? "")
                if let gpu = wf?.gpuLabel {
                    Text(gpu).font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label).help(gpu)
                }
                if compact, let wf {
                    ViewThatFits(in: .horizontal) {
                        Text("\(elapsed)  ·  CPU \(Fmt.cpuUsage(wf.cores, zh: zh))  ·  RSS \(memory)").fixedSize()
                        Text(elapsed).fixedSize()
                    }.font(.system(size: 12)).foregroundStyle(LFGN.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !compact {
                Group {
                    if let wf { WorkflowStatus(status: wf.status, zh: zh) }
                    else { Text(zh ? "状态" : "Status") }
                }.frame(width: statusWidth, alignment: .leading)
                let count = wf == nil ? (zh ? "进程" : "Processes") : (wf?.procCount.map(String.init) ?? "—")
                taskMetrics(elapsed: wf == nil ? nil : elapsed, count: width >= 990 ? count : nil,
                            cpu: wf?.cores, rss: wf?.rssGb)
            }
            VStack(alignment: .trailing, spacing: 5) {
                if let wf {
                    if compact { WorkflowStatus(status: wf.status, zh: zh) }
                    Text(wf.steps(zh)).font(.system(size: 12))
                        .foregroundStyle(wf.previousProgress == true ? LFGN.muted : LFGN.secondary)
                    if let pct = wf.progressPct {
                        ResourceBar(percent: pct, color: wf.previousProgress == true ? LFGN.muted : LFGN.ink, height: 4)
                    }
                } else { Text(zh ? "进度" : "Progress") }
            }.frame(width: progressWidth, alignment: .trailing)
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .font(.system(size: wf == nil ? 12 : 13).monospacedDigit())
        .foregroundStyle(wf == nil ? LFGN.label : LFGN.ink)
        .padding(.horizontal, taskInset).padding(.vertical, wf == nil ? 8 : 10)
    }

    private func processPreview(_ p: LiveProcess?, title: String) -> some View {
        let elapsed = p.map { Fmt.duration($0.etimes.map(Double.init), zh: zh, compact: true) }
        let pid = p.map { String($0.pid) } ?? "PID"
        let gpu = p.map { Fmt.gpu($0.cards.map(\.index), mib: $0.vram) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(p?.shortCmd ?? title).fontWeight(.medium).truncationMode(.middle).help(p?.shortCmd ?? title)
                if width < 840, let elapsed {
                    Text("PID \(pid)  ·  \(elapsed)").font(.system(size: 12)).foregroundStyle(LFGN.label)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if width >= 840 {
                if width < 990 { Text(pid).frame(width: statusWidth, alignment: .leading) }
                taskMetrics(elapsed: elapsed, count: width >= 990 ? pid : nil, cpu: p?.cores, rss: p?.rssGb)
                Text(gpu ?? (zh ? "显卡 / 显存" : "GPU / VRAM"))
                    .frame(width: progressWidth, alignment: .trailing)
            } else if let p {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(Fmt.cpuUsage(p.cores, zh: zh)) · \(Fmt.rss(p.rssGb)) RSS")
                    if let gpu, !p.devices.isEmpty { Text(gpu).foregroundStyle(LFGN.secondary) }
                }.font(.system(size: 12)).layoutPriority(1)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .font(.system(size: p == nil ? 12 : 13).monospacedDigit())
        .foregroundStyle(p == nil ? LFGN.label : LFGN.ink)
        .padding(.horizontal, taskInset).padding(.vertical, p == nil ? 8 : 10)
    }

    private func myTasks(_ snap: Snapshot) -> some View {
        let workflows = snap.prioritizedWorkflows
        let preview = snap.otherPreview ?? []
        let other = snap.otherCount ?? 0
        let title = (zh ? "独立进程" : "Processes") + (other > preview.count ? "  \(preview.count) / \(other)" : "")
        return VStack(alignment: .leading, spacing: 9) {
            Text(zh ? "我的任务" : "My tasks")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(LFGN.ink)
                .padding(.leading, LFGN.sectionInset)
                .accessibilityAddTraits(.isHeader)
            Button { store.openCurrent() } label: {
                Group {
                    if snap.hasNoActiveTasks {
                        idleTasks(snap)
                    } else if !workflows.isEmpty || other > 0 {
                        NativeCard(padding: 0) {
                            VStack(spacing: 0) {
                                if width >= 840 && !workflows.isEmpty {
                                    workflowPreview(nil).background(LFGN.ink.opacity(0.025))
                                    Divider()
                                }
                                ForEach(workflows) { wf in
                                    if wf.id != workflows.first?.id { Divider().padding(.horizontal, taskInset) }
                                    workflowPreview(wf)
                                }
                                if !preview.isEmpty {
                                    if !workflows.isEmpty { Divider() }
                                    if width >= 840 || !workflows.isEmpty || other > preview.count {
                                        processPreview(nil, title: title).background(LFGN.ink.opacity(0.025))
                                        Divider()
                                    }
                                    ForEach(preview) { p in
                                        if p.id != preview.first?.id { Divider().padding(.horizontal, taskInset) }
                                        processPreview(p, title: title)
                                    }
                                }
                            }.font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.ink)
                        }
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(InteractiveStyle(card: true))
                .accessibilityHint(zh ? "查看当前任务" : "Show current tasks")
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
