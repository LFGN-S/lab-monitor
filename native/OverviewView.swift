import SwiftUI

struct OverviewView: View {
    let store: MonitorStore
    let width: CGFloat
    private var zh: Bool { store.zh }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StatusBanner(store: store)

                if let snap = store.snapshot {
                    hostSummaryStrip(snap)
                    let columns = monitorColumns(width)
                    let cards = snap.gpus ?? []
                    let tasksFirst = columns.count == 1 || cards.count > 2
                    VStack(alignment: .leading, spacing: 15) {
                        if tasksFirst { myTasks(snap) }
                        LazyVGrid(columns: columns, spacing: 14) {
                            cpuCard(snap.cpu)
                            memoryCard(snap.memory)
                            if columns.count != 2 { storageLink(snap.disk) }
                        }
                        if columns.count == 2 { storageLink(snap.disk) }
                        gpuSection(cards)
                        if !tasksFirst { myTasks(snap) }
                    }.opacity(store.isStale ? 0.65 : 1)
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
        available: Double,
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
                SegmentedResourceBar(segments: [
                    BarSegment(fraction: available, color: alert ? LFGN.danger : LFGN.ink)
                ])
                HStack(alignment: .top, spacing: 4) { details }
            }
            .foregroundStyle(LFGN.ink)
        }
    }

    private func cpuCard(_ cpu: CPUMetrics) -> some View {
        let total = max(1, Double(cpu.totalCores))
        let label = (cpu.estimated == true ? (zh ? "估算" : "Est. ") : "") + (zh ? "空闲" : "Idle")
        return resourceCard("CPU", summary: label, value: Fmt.cores(cpu.idleCores),
                            unit: "/ \(cpu.totalCores) \(zh ? "核" : "cores")",
                            available: cpu.idleCores / total) {
            MicroStat(label: zh ? "我的" : "Mine", value: Fmt.cpuUsage(cpu.mineCores, zh: zh))
            Spacer()
            MicroStat(label: zh ? "已用" : "Busy", value: Fmt.pct(cpu.effectiveBusyPct))
            Spacer()
            MicroStat(label: zh ? "I/O 等待" : "I/O wait", value: Fmt.pct(cpu.iowaitPct), alignment: .trailing)
        }
    }

    private func memoryCard(_ mem: MemoryMetrics) -> some View {
        resourceCard(zh ? "内存" : "Memory", summary: zh ? "可用" : "Available",
                     value: Fmt.gib(mem.freeGb), unit: "/ \(Fmt.gib(mem.totalGb))",
                     available: mem.freeGb / max(1, mem.totalGb)) {
            MicroStat(label: zh ? "我的 RSS" : "My RSS", value: Fmt.gib(mem.mineGb))
                .help(zh ? "各进程的 RSS 可能重复计算共享内存。" : "Process RSS may count shared pages more than once.")
            Spacer()
            MicroStat(label: zh ? "已用" : "Used", value: Fmt.pct(mem.usedPct))
            Spacer()
            MicroStat(label: "Swap", value: Fmt.gib(mem.swapUsed), alignment: .trailing)
                .help("\(Fmt.gib(mem.swapUsed)) / \(Fmt.gib(mem.swapTotal))")
        }
    }

    private func storageLink(_ disk: DiskMetrics) -> some View {
        Button { store.selectedSection = .storage } label: {
            if disk.available == false {
                NativeCard(fillHeight: true) {
                    Label(disk.unavailable(zh), systemImage: "internaldrive").foregroundStyle(LFGN.danger)
                }
            } else {
                resourceCard("\(zh ? "存储" : "Storage") (\(disk.mount))",
                             summary: disk.alert ? (zh ? "剩余空间紧张" : "Low free space") : (zh ? "剩余" : "Free"),
                             value: Fmt.gib(disk.freeGb), unit: "/ \(Fmt.gib(disk.totalGb))",
                             available: disk.freePct / 100, alert: disk.alert) {
                    DiskChange(disk: disk, hours: 1, zh: zh, alignment: .leading)
                    Spacer()
                    DiskChange(disk: disk, hours: 24, zh: zh)
                }.contentShape(Rectangle())
            }
        }.buttonStyle(.plain).help(zh ? "查看存储分析" : "Show storage")
    }

    // MARK: - GPU devices

    @ViewBuilder private func gpuSection(_ cards: [GPUMetrics]) -> some View {
        if let issue = gpuIssue(store.snapshot?.gpuStatus, zh) {
            NativeCard(padding: 14) { Text(issue).font(.system(size: 13)).foregroundStyle(LFGN.label) }
        } else if cards.count > 4 {
            NativeCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(cards) { gpu in
                        if gpu.index != cards.first?.index { Divider() }
                        HStack(spacing: 12) {
                            Text("GPU \(gpu.index)").fontWeight(.semibold)
                            Text(Fmt.pct(gpu.utilPct)).frame(width: 55, alignment: .trailing)
                            Text(memoryReading(gpu))
                            Spacer(minLength: 0)
                            if width >= 700 { Text(sensors(gpu)).foregroundStyle(LFGN.label) }
                        }.font(.system(size: 13).monospacedDigit())
                        ownership(gpu)
                    }
                }
            }
        } else if !cards.isEmpty {
            LazyVGrid(columns: monitorColumns(width, limit: min(2, cards.count)), spacing: 14) {
                ForEach(cards) { gpu in gpuCard(gpu) }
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
        NativeCard(padding: 14, fillHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("GPU \(gpu.index)").font(.system(size: 14, weight: .semibold)).fixedSize()
                    Text(gpu.shortName.replacingOccurrences(of: " Generation", with: ""))
                        .foregroundStyle(LFGN.label).lineLimit(1).help(gpu.name)
                    Spacer(minLength: 0)
                    Text(sensors(gpu)).foregroundStyle(LFGN.label).fixedSize()
                }
                gauge(zh ? "利用率" : "Utilization", Fmt.pct(gpu.utilPct), gpu.utilPct, LFGN.gpu(gpu.index))
                gauge(zh ? "显存" : "VRAM", memoryReading(gpu), gpu.vramPct, LFGN.gpu(gpu.index).opacity(0.7))
                Divider()
                ownership(gpu)
            }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.ink)
        }
    }

    private func gauge(_ title: String, _ reading: String, _ pct: Double?, _ color: Color) -> some View {
        HStack(spacing: 9) {
            Text(title).foregroundStyle(LFGN.label).frame(width: zh ? 38 : 59, alignment: .leading)
            SegmentedResourceBar(segments: [BarSegment(fraction: (pct ?? 0) / 100, color: color)], height: 5)
                .opacity(pct == nil ? 0 : 1)
            Text(reading).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.85)
                .frame(width: 128, alignment: .trailing)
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
                            .foregroundColor(mine ? LFGN.series : LFGN.ink)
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

    private func myTasks(_ snap: Snapshot) -> some View {
        let workflows = snap.prioritizedWorkflows
        let other = snap.otherCount ?? 0
        let summary: String
        if workflows.isEmpty && other == 0 {
            summary = zh ? "未发现活跃任务" : "No visible active tasks"
        } else {
            var parts: [String] = []
            if !workflows.isEmpty {
                parts.append(zh ? "\(workflows.count) 个工作流" :
                             "\(workflows.count) \(workflows.count == 1 ? "workflow" : "workflows")")
            }
            if other > 0 {
                let prefix = workflows.isEmpty ? "" : (zh ? "其他" : "other ")
                parts.append(zh ? "\(other) 个\(prefix)活跃进程" :
                             "\(other) \(prefix)active \(other == 1 ? "process" : "processes")")
            }
            summary = parts.joined(separator: " · ")
        }
        return VStack(alignment: .leading, spacing: 9) {
            Button { store.openCurrent() } label: {
                HStack {
                    Text(zh ? "我的任务" : "My tasks").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LFGN.ink)
                    Spacer()
                    Text(summary).font(.system(size: 12).monospacedDigit())
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                }.foregroundStyle(LFGN.series).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !workflows.isEmpty || other > 0 {
                NativeCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(workflows.prefix(3)) { wf in
                            if wf.id != workflows.first?.id { Divider().padding(.horizontal, 14) }
                            Button { store.openCurrent(wf.id) } label: {
                                HStack(spacing: 12) {
                                    Text(wf.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                        .help(wf.name).frame(maxWidth: .infinity, alignment: .leading)
                                    WorkflowStatus(status: wf.status, zh: zh)
                                    if width >= 660 {
                                        SegmentedResourceBar(segments: [
                                            BarSegment(fraction: wf.effectiveProgressPct / 100, color: LFGN.ink)
                                        ], height: 4).frame(width: width * 0.18).opacity(wf.hasProgress ? 1 : 0)
                                    }
                                    Text(wf.steps(zh)).foregroundStyle(LFGN.label)
                                        .frame(minWidth: width >= 660 ? 150 : 82, alignment: .trailing)
                                    DisclosureArrow(open: false)
                                }.padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if workflows.isEmpty {
                            ForEach(snap.otherPreview ?? []) { p in
                                if p.id != snap.otherPreview?.first?.id { Divider().padding(.horizontal, 14) }
                                HStack(spacing: 14) {
                                    Text(p.shortCmd).lineLimit(1).truncationMode(.middle).help(p.shortCmd)
                                    Spacer()
                                    if !p.devices.isEmpty {
                                        let slots = p.cards.map { String($0.index) }.joined(separator: ", ")
                                        Text("GPU \(slots) · \(Fmt.mib(p.vram))").foregroundStyle(LFGN.series)
                                    }
                                    Text(Fmt.cpuUsage(p.cores, zh: zh))
                                    Text("\(Fmt.rss(p.rssGb)) RSS")
                                }.padding(.horizontal, 14).padding(.vertical, 11)
                            }
                        }
                    }.font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.ink)
                }
            }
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
