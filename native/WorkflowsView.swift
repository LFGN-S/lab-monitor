import SwiftUI
import AppKit

struct WorkflowsView: View {
    let store: MonitorStore
    let width: CGFloat

    @State private var expandedWorkflows: Set<String> = []
    @State private var showFullOtherCommands: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                StatusBanner(store: store)

                if let snap = store.snapshot {
                    if let running = snap.workflows, !running.isEmpty { activeSection(running) }
                    if (snap.workflows ?? []).isEmpty && (snap.otherMyProcs ?? []).isEmpty {
                        Text(store.zh ? "无活跃进程" : "No active processes").foregroundStyle(LFGN.label)
                    }

                    let others = snap.otherMyProcs ?? []
                    if !others.isEmpty {
                        otherProcessesSection(others)
                    }

                } else if (store.workflowPage?.total ?? 0) == 0 {
                    ContentUnavailableView(
                        store.zh ? "等待数据" : "Waiting for Telemetry",
                        systemImage: "point.3.connected.trianglepath.dotted"
                    )
                    .frame(maxWidth: .infinity, minHeight: 320)
                }
                if let err = store.historyError {
                    Text(err).foregroundStyle(LFGN.danger)
                }
                if let page = store.workflowPage, page.total > 0 || page.status != "all" {
                    recentSection(page)
                }
            }
            .padding(20)
        }
    }

    // MARK: - Active Workflows

    private func activeSection(_ workflows: [WorkflowInfo]) -> some View {
        let zh = store.zh
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeaderRow(
                title: zh ? "Snakemake 任务" : "Snakemake Workflows",
                subtitle: workflows.isEmpty ? nil : "\(workflows.count)"
            )

            if workflows.isEmpty {
                NativeCard(padding: 20) {
                    Text(zh ? "当前无运行中的 Snakemake 任务。" : "No active Snakemake workflows.")
                        .font(.system(size: 13))
                        .foregroundStyle(LFGN.label)
                }
            } else {
                VStack(spacing: 12) {
                    ForEach(workflows) { wf in
                        workflowCard(wf)
                    }
                }
            }
        }
    }

    private func workflowCard(_ wf: WorkflowInfo) -> some View {
        let zh = store.zh
        let isExpanded = expandedWorkflows.contains(wf.id)
        let (statusText, statusColor) = workflowStatusBadge(wf.status, zh: zh)
        let children = wf.children ?? []
        let compact = width < 620
        let heading = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                              : AnyLayout(HStackLayout(alignment: .top, spacing: 12))

        return NativeCard(
            accentBorder: wf.status == "error" ? LFGN.danger.opacity(0.55) : nil,
            leftAccent: statusColor
        ) {
            VStack(alignment: .leading, spacing: 11) {
                heading {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            Text(wf.name)
                                .font(.system(.headline, design: .monospaced).weight(.medium))
                                .foregroundStyle(LFGN.ink)
                                .textSelection(.enabled)
                            StatusIndicator(text: statusText, color: statusColor, prominent: wf.status == "error")
                        }

                        HStack(spacing: 10) {
                            Text("PID \(String(wf.pid))")
                            if let cwd = wf.cwd, !cwd.isEmpty {
                                Text(cwd)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(LFGN.label)
                    }

                    if !compact { Spacer(minLength: 12) }

                    HStack(spacing: 18) {
                        MicroStat(label: "CPU", value: "\(Fmt.cores(wf.cores)) \(zh ? "核" : "cores")", alignment: compact ? .leading : .trailing)
                        MicroStat(label: "RSS", value: Fmt.gib(wf.rssGb), alignment: compact ? .leading : .trailing)
                        MicroStat(label: zh ? "已运行" : "Elapsed", value: Fmt.duration(wf.elapsedS, zh: zh), alignment: compact ? .leading : .trailing)
                    }
                }

                if wf.hasProgress {
                    VStack(alignment: .leading, spacing: 5) {
                        SegmentedResourceBar(
                            segments: [BarSegment(fraction: wf.effectiveProgressPct / 100.0, color: wf.status == "error" ? LFGN.danger : LFGN.ink)],
                            height: 5
                        )
                        HStack {
                            Text("\(wf.finishedSteps ?? 0) / \(wf.totalSteps ?? 0) \(zh ? "步" : "steps") · \(Fmt.pct(wf.effectiveProgressPct))")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(LFGN.ink)
                            Spacer()
                            if let logAge = wf.logAgeS {
                                Text("\(zh ? "日志" : "Log") \(Fmt.ago(Double(logAge), zh: zh))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LFGN.label)
                            }
                            if let progressAt = wf.progressAt {
                                Text("· \(zh ? "步数变化" : "Step Δ") \(Fmt.stamp(progressAt))")
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(LFGN.label)
                            }
                        }
                    }
                } else {
                    Text(zh ? "暂未解析到步数进度" : "Step count unavailable")
                        .font(.system(size: 12))
                        .foregroundStyle(LFGN.label)
                }

                if let err = wf.errorSummary, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(LFGN.danger)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LFGN.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                if compact, !children.isEmpty, let rules = wf.activeRulesText {
                    QuietBadge(text: rules)
                }
                HStack(alignment: .center, spacing: 8) {
                    if let rules = wf.activeRulesText, !compact || children.isEmpty {
                        QuietBadge(text: rules, color: LFGN.secondary)
                    }

                    if !compact { Spacer() }

                    if !children.isEmpty {
                        let summary = groupedProcessSummary(children)
                        Text(summary)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(LFGN.label)
                            .lineLimit(1)
                            .help(summary)
                        if compact { Spacer(minLength: 0) }

                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                if isExpanded {
                                    expandedWorkflows.remove(wf.id)
                                } else {
                                    expandedWorkflows.insert(wf.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(isExpanded
                                     ? (zh ? "收起详情" : "Hide details")
                                     : (zh ? "进程详情 (\(children.count))" : "Process details (\(children.count))"))
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 12).weight(.semibold))
                            }
                            .font(.system(size: 12).weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }

                if isExpanded && !children.isEmpty {
                    Divider().overlay(LFGN.line)
                    ProcessListTable(rows: children, fullCommand: true, zh: zh, compact: compact)
                }
            }
        }
    }

    private func groupedProcessSummary(_ rows: [ProcessRow]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for r in rows {
            let key = r.displayShortCmd
            if counts[key] == nil { order.append(key) }
            counts[key, default: 0] += 1
        }
        return order.prefix(3).map { key in
            let c = counts[key] ?? 1
            return c > 1 ? "\(key) ×\(c)" : key
        }.joined(separator: " · ")
    }

    // MARK: - Other Processes

    private func otherProcessesSection(_ rows: [ProcessRow]) -> some View {
        let zh = store.zh
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeaderRow(
                title: zh ? "其他进程" : "Other Processes",
                subtitle: "\(rows.count)"
            ) {
                Toggle(zh ? "完整命令" : "Full commands", isOn: $showFullOtherCommands)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 12))
                    .foregroundStyle(LFGN.secondary)
            }

            NativeCard(padding: 12) {
                ProcessListTable(rows: rows, fullCommand: showFullOtherCommands, zh: zh, compact: width < 620)
            }
        }
    }

    // MARK: - Recent Workflows

    private func recentSection(_ page: WorkflowPage) -> some View {
        let zh = store.zh
        let filtered = page.rows
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeaderRow(
                title: zh ? "任务历史" : "Workflow History",
                subtitle: "\(page.total)"
            ) {
                MonitorPicker(selection: Binding(get: { store.taskFilter }, set: { store.tasks(status: $0) }), options: [
                    ("all", zh ? "全部" : "All"), ("completed", zh ? "已完成" : "Completed"),
                    ("failed", zh ? "失败" : "Failed"), ("unknown", zh ? "未知" : "Unknown")
                ])
            }
            if page.pageCount > 1 {
                HStack(spacing: 12) {
                    Spacer()
                    Button { store.tasks(status: page.status, page: page.page - 1) } label: {
                        Image(systemName: "chevron.left")
                    }.disabled(page.page == 0 || store.loadingHistory)
                        .accessibilityLabel(zh ? "上一页" : "Previous page")
                    Text("\(page.page + 1) / \(page.pageCount)").monospacedDigit()
                    Button { store.tasks(status: page.status, page: page.page + 1) } label: {
                        Image(systemName: "chevron.right")
                    }.disabled(page.page + 1 >= page.pageCount || store.loadingHistory)
                        .accessibilityLabel(zh ? "下一页" : "Next page")
                }.foregroundStyle(LFGN.secondary)
            }

            NativeCard(padding: 0) {
                if filtered.isEmpty {
                    Text(zh ? "无匹配记录" : "No matching workflows")
                        .font(.system(size: 13))
                        .foregroundStyle(LFGN.label)
                        .padding(16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, row in
                            recentWorkflowRow(row)
                            if idx < filtered.count - 1 {
                                Divider().padding(.horizontal, 16)
                            }
                        }
                    }
                }
            }
        }
    }

    private func recentWorkflowRow(_ row: RecentWorkflow) -> some View {
        let zh = store.zh
        let (statusText, statusColor) = workflowStatusBadge(row.status, zh: zh)
        let layout = width < 740 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 4) {
            layout {
                HStack {
                    Text(row.name).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(row.name)
                    Spacer()
                    StatusIndicator(text: statusText, color: statusColor, prominent: row.status == "failed")
                        .frame(width: 94, alignment: .leading)
                }
                HStack(spacing: width < 740 ? 10 : 18) {
                    Text((row.totalSteps ?? 0) > 0 ? "\(row.finishedSteps ?? 0) / \(row.totalSteps ?? 0)" : "—")
                        .frame(width: 82, alignment: .trailing)
                    if width < 740 { Spacer(minLength: 0) }
                    Text("\(zh ? "峰值" : "Peak") \(Fmt.cores(row.peakCores))c · \(Fmt.gib(row.peakRssGb))")
                        .frame(width: 164, alignment: .trailing)
                    Text(Fmt.fullStamp(row.ended)).frame(width: 114, alignment: .trailing)
                }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
            }

            if let err = row.errorSummary, !err.isEmpty {
                Text(err)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(LFGN.danger)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 40)
    }
}

// MARK: - Process List Subtable

struct ProcessListTable: View {
    let rows: [ProcessRow]
    let fullCommand: Bool
    let zh: Bool
    let compact: Bool

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("PID")
                    .frame(width: 64, alignment: .leading)
                if compact { Spacer(minLength: 0) }
                Text(zh ? "CPU 核" : "CPU")
                    .frame(width: 64, alignment: .trailing)
                Text("RSS")
                    .frame(width: 72, alignment: .trailing)
                Text(zh ? "已运行" : "Elapsed")
                    .frame(width: 70, alignment: .trailing)
                if !compact {
                    Text(zh ? "命令" : "Command")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 12).weight(.medium))
            .foregroundStyle(LFGN.label)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            Divider().overlay(LFGN.line)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, proc in
                        layout {
                            HStack(spacing: 10) {
                                Text(String(proc.pid))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(LFGN.label)
                                    .frame(width: 64, alignment: .leading)
                                if compact { Spacer(minLength: 0) }

                                Text(Fmt.cores(proc.cores))
                                    .font(.system(size: 12).monospacedDigit().weight(.medium))
                                    .foregroundStyle(LFGN.ink)
                                    .frame(width: 64, alignment: .trailing)

                                Text(Fmt.gib(proc.rssGb))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(LFGN.ink)
                                    .frame(width: 72, alignment: .trailing)

                                Text(Fmt.duration(Double(proc.etimes), zh: zh, compact: true))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(LFGN.label)
                                    .frame(width: 70, alignment: .trailing)
                            }

                            HStack(alignment: .top, spacing: 10) {
                                Text(fullCommand ? proc.args : proc.displayShortCmd)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(LFGN.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(proc.args, forType: .string)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 12))
                                        .foregroundStyle(LFGN.controlLine)
                                }
                                .buttonStyle(.plain)
                                .help(zh ? "复制完整命令" : "Copy full command")
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 9)
                        .background(idx.isMultiple(of: 2) ? Color.clear : LFGN.paper.opacity(0.6))
                    }
                }
            }
            .frame(maxHeight: 280)
        }
    }
}
