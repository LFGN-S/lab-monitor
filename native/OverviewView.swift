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

                    let columns = monitorColumns(width)
                    VStack(spacing: 14) {
                        LazyVGrid(columns: columns, spacing: 14) {
                            cpuCard(snap.cpu)
                            memoryCard(snap.memory)
                            if columns.count != 2 { storageCard(snap.disk) }
                        }
                        if columns.count == 2 { storageCard(snap.disk) }
                    }
                    .opacity(store.isStale ? 0.65 : 1)

                    gpuSection(snap.gpus ?? [])
                        .opacity(store.isStale ? 0.65 : 1)

                    if let workflows = snap.workflows, !workflows.isEmpty {
                        workflowsPreviewSection(workflows).opacity(store.isStale ? 0.65 : 1)
                    }
                } else if store.isConnecting {
                    loadingPlaceholder
                } else {
                    Button(store.zh ? "服务器设置…" : "Server Settings…") { store.openSettings?() }
                }
            }
            .padding(20)
        }
    }

    // MARK: - Host Strip

    private func hostSummaryStrip(_ snap: Snapshot) -> some View {
        let zh = store.zh
        let loadText = snap.loadAvg.map { String(format: "%.2f", $0) }.joined(separator: " / ")
        let layout = width < 640 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(zh ? "资源概览" : "Resource Overview")
                .font(.system(size: 23, weight: .regular, design: .serif))
                .foregroundStyle(LFGN.ink)

            if width >= 640 { Spacer(minLength: 8) }

            HStack(spacing: 16) {
                Text("\(zh ? "更新于" : "Updated") \(Fmt.stamp(snap.timestamp))")
                Text("\(zh ? "负载" : "Load") \(loadText)")
                Text("\(zh ? "运行" : "Uptime") \(Fmt.duration(snap.uptimeS, zh: zh))")
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(LFGN.secondary)
        }
    }

    // MARK: - CPU Card

    private func cpuCard(_ cpu: CPUMetrics) -> some View {
        let zh = store.zh
        let total = max(1, Double(cpu.totalCores))
        let mineFrac = cpu.mineCores / total
        let othersFrac = cpu.othersCores / total
        let pctLabel = (cpu.estimated == true ? (zh ? "估算 " : "Estimate ") : "") + Fmt.pct(cpu.effectiveBusyPct)

        return NativeCard(fillHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("CPU")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LFGN.ink)
                    Spacer()
                    Text(pctLabel)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(LFGN.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Fmt.cores(cpu.usedCores))
                        .font(.system(size: 28, weight: .medium).monospacedDigit())
                        .foregroundStyle(LFGN.ink)
                    Text("/ \(cpu.totalCores) \(zh ? "核" : "cores")")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(LFGN.label)
                }

                SegmentedResourceBar(segments: [
                    BarSegment(fraction: mineFrac, color: LFGN.ink),
                    BarSegment(fraction: othersFrac, color: LFGN.controlLine)
                ])

                MiniSparkline(
                    points: store.sparklineHistory,
                    extractor: { $0.totalUsedCores },
                    color: LFGN.series,
                    minY: 0,
                    maxY: Double(cpu.totalCores)
                )

                HStack {
                    MicroStat(label: zh ? "我的" : "Mine", value: Fmt.cores(cpu.mineCores), swatchColor: LFGN.ink)
                    Spacer()
                    MicroStat(label: zh ? "其他及系统" : "Other + sys", value: Fmt.cores(cpu.othersCores), swatchColor: LFGN.controlLine)
                    Spacer()
                    MicroStat(label: zh ? "空闲" : "Idle", value: Fmt.cores(cpu.idleCores), swatchColor: LFGN.line, swatchOutlined: true, alignment: .trailing)
                }

                Divider().overlay(LFGN.line)

                HStack {
                    Text(zh ? "I/O 等待" : "I/O wait")
                        .font(.system(size: 12))
                        .foregroundStyle(LFGN.secondary)
                    Spacer()
                    Text(cpu.iowaitPct == nil ? "—" : Fmt.pct(cpu.iowaitPct))
                        .font(.system(size: 12).monospacedDigit().weight(.medium))
                        .foregroundStyle(LFGN.ink)
                }
            }
        }
    }

    // MARK: - Memory Card

    private func memoryCard(_ mem: MemoryMetrics) -> some View {
        let zh = store.zh
        let total = max(1, mem.totalGb)
        let used = mem.effectiveUsedGb
        let mineFrac = min(1, mem.mineGb / total)
        let othersFrac = max(0, min(1 - mineFrac, (used - mem.mineGb) / total))

        return NativeCard(fillHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(zh ? "内存" : "Memory")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LFGN.ink)
                    Spacer()
                    Text(Fmt.pct(mem.usedPct))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(LFGN.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Fmt.gib(used))
                        .font(.system(size: 28, weight: .medium).monospacedDigit())
                        .foregroundStyle(LFGN.ink)
                    Text("/ \(Fmt.gib(mem.totalGb))")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(LFGN.label)
                }

                SegmentedResourceBar(segments: [
                    BarSegment(fraction: mineFrac, color: LFGN.ink),
                    BarSegment(fraction: othersFrac, color: LFGN.controlLine)
                ])

                MiniSparkline(
                    points: store.sparklineHistory,
                    extractor: { $0.memUsedGb },
                    color: LFGN.series,
                    minY: 0,
                    maxY: mem.totalGb
                )

                HStack {
                    MicroStat(label: zh ? "可用" : "Available", value: Fmt.gib(mem.freeGb))
                    Spacer()
                    MicroStat(label: zh ? "我的 RSS" : "My RSS", value: Fmt.gib(mem.mineGb), swatchColor: LFGN.ink, alignment: .trailing)
                }

                Divider().overlay(LFGN.line)

                HStack {
                    Text("Swap")
                        .font(.system(size: 12))
                        .foregroundStyle(LFGN.secondary)
                    Spacer()
                    Text("\(Fmt.gib(mem.swapUsed)) / \(Fmt.gib(mem.swapTotal))")
                        .font(.system(size: 12).monospacedDigit().weight(.medium))
                        .foregroundStyle(LFGN.ink)
                }
            }
        }
    }

    // MARK: - Storage Card

    @ViewBuilder
    private func storageCard(_ disk: DiskMetrics) -> some View {
        if disk.available == false {
            NativeCard(fillHeight: true) {
                Label(disk.unavailable(store.zh), systemImage: "internaldrive")
                    .foregroundStyle(LFGN.danger)
            }
        } else { availableStorageCard(disk) }
    }

    private func availableStorageCard(_ disk: DiskMetrics) -> some View {
        let zh = store.zh
        let isAlert = disk.alert
        let barColor: Color = isAlert ? LFGN.danger : LFGN.controlLine

        return NativeCard(accentBorder: isAlert ? LFGN.danger.opacity(0.6) : nil, fillHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(zh ? "存储" : "Storage") (\(disk.mount))")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LFGN.ink)
                    Spacer()
                    Text(Fmt.gib(disk.totalGb))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(LFGN.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Fmt.gib(disk.freeGb))
                        .font(.system(size: 28, weight: .medium).monospacedDigit())
                        .foregroundStyle(isAlert ? LFGN.danger : LFGN.ink)
                    Text(zh ? "剩余" : "Free")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(LFGN.label)
                }

                SegmentedResourceBar(segments: [
                    BarSegment(fraction: min(1, disk.usedPct / 100.0), color: barColor)
                ])

                MiniSparkline(
                    points: store.sparklineHistory,
                    extractor: { $0.diskFreeGb },
                    color: isAlert ? LFGN.danger : LFGN.ink,
                    minY: nil,
                    maxY: nil
                )

                HStack {
                    MicroStat(label: zh ? "已用" : "Used", value: String(format: "%.2f%%", disk.usedPct))
                    Spacer()
                    MicroStat(label: zh ? "1 小时" : "1h change", value: Fmt.deltaGib(disk.changes?["1"] ?? nil))
                    Spacer()
                    MicroStat(label: zh ? "24 小时" : "24h change", value: Fmt.deltaGib(disk.changes?["24"] ?? nil), alignment: .trailing)
                }

                Divider().overlay(LFGN.line)

                HStack {
                    Text(isAlert ? (zh ? "剩余空间紧张" : "Low free space") : (zh ? "\(disk.mount) 当前可用" : "Available on \(disk.mount)"))
                        .font(.system(size: 12))
                        .foregroundStyle(isAlert ? LFGN.danger : LFGN.secondary)
                    Spacer()
                    Text(String(format: "%.2f%%", disk.freePct))
                        .font(.system(size: 12).monospacedDigit().weight(.medium))
                        .foregroundStyle(isAlert ? LFGN.danger : LFGN.ink)
                }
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
                            HStack(spacing: 12) {
                                Text("GPU \(gpu.index)").fontWeight(.semibold)
                                if width > 640 {
                                    Text(gpu.shortName).foregroundStyle(LFGN.label).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Text(Fmt.pct(gpu.utilPct)).frame(width: 54, alignment: .trailing)
                                Text("\(Fmt.mib(gpu.usedMib)) / \(Fmt.mib(gpu.totalMib))")
                                    .frame(width: 164, alignment: .trailing)
                                if width > 410 {
                                    Text(gpu.tempC.map { "\(Int($0.rounded())) °C" } ?? "—")
                                        .frame(width: 52, alignment: .trailing)
                                }
                                if width > 540 {
                                    Text(gpu.watts.map { "\(Int($0.rounded())) W" } ?? "—")
                                        .frame(width: 62, alignment: .trailing)
                                }
                            }.font(.system(size: 13).monospacedDigit())
                            gpuProcesses(gpu)
                        }
                    }
                }
            } else if !gpus.isEmpty {
                LazyVGrid(columns: monitorColumns(width, limit: 2), spacing: 14) {
                    ForEach(gpus) { gpu in
                        gpuCard(gpu)
                    }
                }
            }
        }
    }

    private func gpuCard(_ gpu: GPUMetrics) -> some View {
        let zh = store.zh
        let util = gpu.utilPct ?? 0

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
                SegmentedResourceBar(segments: [BarSegment(fraction: min(1, util / 100), color: LFGN.ink)], height: 5)
                    .opacity(gpu.utilPct == nil ? 0 : 1)
                HStack {
                    Text(gpu.tempC.map { "\(Int($0.rounded())) °C" } ?? "—")
                    Spacer()
                    let watts = gpu.watts.map { "\(Int($0.rounded())) W" } ?? "—"
                    Text(watts + (gpu.limitW.map { " / \(Int($0.rounded())) W" } ?? ""))
                }.font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.secondary)
                gpuProcesses(gpu)
            }
        }
    }

    @ViewBuilder private func gpuProcesses(_ gpu: GPUMetrics) -> some View {
        if let procs = gpu.processes {
            if !procs.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(procs) { proc in
                        HStack(spacing: 8) {
                            Text(proc.user ?? "—")
                                .font(.system(size: 12).weight(.medium))
                                .foregroundStyle(proc.isMe == true ? LFGN.ink : LFGN.secondary)
                            Text("PID \(String(proc.pid)) · \(proc.command ?? "—")")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(LFGN.label)
                                .lineLimit(1)
                            Spacer()
                            Text(Fmt.mib(proc.usedMib))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(LFGN.ink)
                        }
                        .padding(.leading, proc.isMe == true ? 8 : 0)
                        .overlay(alignment: .leading) {
                            if proc.isMe == true {
                                Rectangle()
                                    .fill(LFGN.gold)
                                    .frame(width: 2)
                            }
                        }
                    }
                }
            }
        } else {
            Text(store.zh ? "计算进程信息不可用" : "Compute process list unavailable")
                .font(.system(size: 12))
                .foregroundStyle(LFGN.label)
        }
    }

    // MARK: - Active Workflows Preview

    private func workflowsPreviewSection(_ workflows: [WorkflowInfo]) -> some View {
        let zh = store.zh
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeaderRow(
                title: zh ? "Snakemake 任务" : "Snakemake Workflows",
                subtitle: workflows.isEmpty ? nil : "\(workflows.count)"
            ) {
                Button {
                    store.selectedSection = .workflows
                } label: {
                    HStack(spacing: 3) {
                        Text(zh ? "查看全部" : "View all")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12))
                    }
                    .font(.system(size: 12).weight(.medium))
                    .foregroundStyle(LFGN.gold)
                }
                .buttonStyle(.plain)
            }

            if workflows.isEmpty {
                NativeCard(padding: 14) {
                    Text(zh ? "当前无运行中的 Snakemake 任务。" : "No active Snakemake workflows.")
                        .font(.system(size: 13))
                        .foregroundStyle(LFGN.label)
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(workflows) { wf in
                        Button {
                            store.selectedSection = .workflows
                        } label: {
                            workflowCompactRow(wf)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func workflowCompactRow(_ wf: WorkflowInfo) -> some View {
        let zh = store.zh
        let (statusText, statusColor) = workflowStatusBadge(wf.status, zh: zh)
        let layout = width < 620 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                 : AnyLayout(HStackLayout(spacing: 10))

        return NativeCard(leftAccent: statusColor, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                layout {
                    HStack(spacing: 10) {
                        Text(wf.name)
                            .font(.system(size: 13).monospacedDigit().weight(.medium))
                            .foregroundStyle(LFGN.ink)
                            .lineLimit(1)
                        StatusIndicator(text: statusText, color: statusColor, prominent: wf.status == "error")
                            .fixedSize()
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 14) {
                        Text("\(Fmt.cores(wf.cores)) \(zh ? "核" : "cores")")
                        Text("\(Fmt.gib(wf.rssGb)) RSS")
                        Text("\(zh ? "已运行" : "Elapsed") \(Fmt.duration(wf.elapsedS, zh: zh))")
                            .foregroundStyle(LFGN.label)
                        if width < 620 { Spacer(minLength: 0) }
                        Image(systemName: "chevron.right").foregroundStyle(LFGN.controlLine)
                    }
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(LFGN.ink)
                    .layoutPriority(1)
                }

                if wf.hasProgress {
                    HStack(spacing: 12) {
                        SegmentedResourceBar(
                            segments: [BarSegment(fraction: wf.effectiveProgressPct / 100.0, color: wf.status == "error" ? LFGN.danger : LFGN.ink)],
                            height: 5
                        )
                        Text("\(wf.finishedSteps ?? 0) / \(wf.totalSteps ?? 0) \(zh ? "步" : "steps") · \(Fmt.pct(wf.effectiveProgressPct))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(LFGN.secondary)
                    }
                }

                if let rule = wf.activeRulesText {
                    HStack {
                        Text(rule)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(LFGN.secondary)
                            .lineLimit(1)
                        Spacer()
                        if let children = wf.children, !children.isEmpty {
                            Text("\(zh ? "进程详情" : "Processes") (\(children.count))")
                                .font(.system(size: 12))
                                .foregroundStyle(LFGN.label)
                        }
                    }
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

func workflowStatusBadge(_ status: String, zh: Bool) -> (String, Color) {
    switch status {
    case "error":
        return (zh ? "日志含报错" : "Error in log", LFGN.danger)
    case "stalled":
        return (zh ? "低 CPU · 静默" : "Low CPU · quiet log", LFGN.controlLine)
    case "completed":
        return (zh ? "已完成" : "Completed", LFGN.online)
    case "failed":
        return (zh ? "失败" : "Failed", LFGN.danger)
    case "unknown":
        return (zh ? "结果未知" : "Unknown", LFGN.controlLine)
    default:
        return (zh ? "运行中" : "Running", LFGN.gold)
    }
}
