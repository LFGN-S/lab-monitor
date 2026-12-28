import SwiftUI
import AppKit

struct WorkflowsView: View {
    let store: MonitorStore
    let width: CGFloat

    @State private var inspection = WorkflowInspection()
    @State private var visibleWorkflow: WorkflowInfo.ID?
    @State private var showFullOtherCommands = false
    @State private var fullCommands: Set<WorkflowInfo.ID> = []

    private var activeIDs: [String] { store.snapshot?.workflows?.map(\.id) ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            if let workflows = store.snapshot?.workflows, !workflows.isEmpty {
                // Keep the buttons in reach after jumping down a long list.
                WorkflowHeading(summary: store.workflowSummary, zh: store.zh, onIssue: { status in
                    if let id = inspection.nextIssue(status, in: workflows) {
                        Task { await reveal(id) }
                    }
                })
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10)
            }
            processList
        }
    }

    private var processList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StatusBanner(store: store)
                if let snap = store.snapshot {
                    let active = snap.workflows ?? []
                    let others = snap.otherMyProcs ?? []
                    if !active.isEmpty { activeSection(inspection.rows(active)) }
                    if active.isEmpty && others.isEmpty {
                        Text(store.zh ? "无活跃进程" : "No active processes").foregroundStyle(LFGN.label)
                    }
                    if !others.isEmpty { otherProcessesSection(others) }
                } else if store.isConnecting && (store.workflowPage?.total ?? 0) == 0 {
                    ContentUnavailableView(store.zh ? "等待数据" : "Waiting for Telemetry",
                                           systemImage: "point.3.connected.trianglepath.dotted")
                        .frame(maxWidth: .infinity, minHeight: 320)
                }
                if let err = store.historyError { Text(err).foregroundStyle(LFGN.danger) }
                if let page = store.workflowPage, page.total > 0 || page.status != "all" {
                    recentSection(page)
                }
            }.padding([.horizontal, .bottom], 20)
                .padding(.top, activeIDs.isEmpty ? 20 : 0)
        }
        .scrollPosition(id: $visibleWorkflow, anchor: .top)
        .onChange(of: activeIDs) { _, ids in
            inspection.refresh(ids)
            fullCommands.formIntersection(ids)
        }
        .task(id: store.workflowTarget) {
            if let id = store.workflowTarget { await reveal(id) }
        }
    }

    private func reveal(_ id: WorkflowInfo.ID) async {
        guard let workflow = store.snapshot?.workflows?.first(where: { $0.id == id }) else { return }
        inspection.reveal(workflow, in: activeIDs)
        // Scroll once after expanding. New telemetry must never pull the reader back.
        await Task.yield()
        guard !Task.isCancelled, inspection.expanded.contains(id) else { return }
        visibleWorkflow = id
    }

    // MARK: - Active Workflows

    private func activeSection(_ workflows: [WorkflowInfo]) -> some View {
        // Let the scroll view preserve the visible card when earlier jobs finish.
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(workflows) { wf in
                workflowCard(wf).id(wf.id)
            }
        }.scrollTargetLayout()
    }

    private func workflowCard(_ wf: WorkflowInfo) -> some View {
        let zh = store.zh
        let expanded = inspection.expanded.contains(wf.id)
        let children = wf.children ?? []
        let compact = width < (wf.hasWarning ? 680 : 620)
        let heading = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                              : AnyLayout(HStackLayout(spacing: 16))

        return NativeCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                heading {
                    HStack(spacing: 10) {
                        Text(wf.name).font(.system(size: 14, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle).help(wf.name).textSelection(.enabled)
                        WorkflowStatus(status: wf.status, zh: zh)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 18) {
                        Text(Fmt.cpuUsage(wf.cores, zh: zh))
                            .frame(minWidth: compact ? nil : 84, alignment: .trailing)
                        Text("\(Fmt.rss(wf.rssGb)) RSS")
                            .frame(minWidth: compact ? nil : 104, alignment: .trailing)
                    }.font(.system(size: 13, weight: .medium).monospacedDigit()).fixedSize()
                }

                HStack(spacing: 12) {
                    if wf.hasProgress {
                        SegmentedResourceBar(segments: [
                            BarSegment(fraction: wf.effectiveProgressPct / 100, color: LFGN.ink)
                        ], height: 5)
                        Text("\(wf.finishedSteps ?? 0) / \(wf.totalSteps ?? 0) \(zh ? "步" : "steps") · \(Fmt.pct(wf.effectiveProgressPct))")
                            .fixedSize()
                    } else {
                        Text(zh ? "暂无步数进度" : "Step count unavailable").foregroundStyle(LFGN.label)
                        Spacer(minLength: 0)
                    }
                    Text("\(zh ? "已运行" : "Elapsed") \(Fmt.duration(wf.elapsedS, zh: zh))")
                        .foregroundStyle(LFGN.secondary).frame(minWidth: 110, alignment: .trailing)
                }.font(.system(size: 13).monospacedDigit()).lineLimit(1)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        let failed = wf.ruleText(failed: true, detail: expanded)
                        if let rules = wf.ruleText(failed: false, detail: expanded) {
                            ruleRow(wf.status == "error" ? (zh ? "运行中" : "Running") : nil,
                                    rules, expanded: expanded)
                        }
                        if let failed {
                            ruleRow(zh ? "已报错" : "Failed", failed, expanded: expanded, warning: true)
                        } else if wf.status == "error", let error = wf.errorSummary, !error.isEmpty {
                            ruleRow(nil, error, expanded: expanded, warning: true)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(.snappy(duration: 0.18)) { inspection.toggle(wf.id, in: activeIDs) }
                    } label: {
                        HStack(spacing: 5) {
                            Text(expanded ? (zh ? "收起详情" : "Hide details") :
                                (zh ? "进程详情" : "Process details") + (children.isEmpty ? "" : " (\(children.count))"))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 11))
                        }.font(.system(size: 13, weight: .medium))
                    }.buttonStyle(.bordered).fixedSize()
                }
                if expanded {
                    Divider()
                    workflowDetails(wf, children: children)
                }
            }
        }.overlay(alignment: .leading) {
            if wf.hasWarning {
                Capsule().fill(LFGN.warning).frame(width: 3).padding(.vertical, 9)
            }
        }
    }

    private func ruleRow(_ label: String?, _ text: String, expanded: Bool, warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let label {
                Text(label).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(warning ? LFGN.warning : LFGN.label)
                    .frame(width: store.zh ? 42 : 54, alignment: .leading)
            }
            Text(text).font(.system(size: 13, design: .monospaced))
                .foregroundStyle(warning ? LFGN.warning : LFGN.secondary)
                .lineLimit(expanded ? nil : 1).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true).help(text).textSelection(.enabled)
        }
    }

    private func workflowDetails(_ wf: WorkflowInfo, children: [ProcessRow]) -> some View {
        let zh = store.zh
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("PID \(String(wf.pid))").fixedSize()
                if let cwd = wf.cwd, !cwd.isEmpty {
                    Text(cwd).lineLimit(1).truncationMode(.middle).help(cwd).textSelection(.enabled)
                }
                if !children.isEmpty {
                    Spacer(minLength: 0)
                    Toggle(zh ? "完整命令" : "Full commands", isOn: Binding(
                        get: { fullCommands.contains(wf.id) },
                        set: { if $0 { fullCommands.insert(wf.id) } else { fullCommands.remove(wf.id) } }
                    )).toggleStyle(.switch).controlSize(.mini).fixedSize()
                }
            }
            if !children.isEmpty || wf.logAgeS != nil || wf.progressAt != nil {
                HStack(spacing: 10) {
                    if !children.isEmpty {
                        let summary = groupedProcessSummary(children)
                        Text(summary).lineLimit(1).help(summary)
                    }
                    Spacer(minLength: 0)
                    if let age = wf.logAgeS {
                        Text("\(zh ? "日志" : "Log") \(Fmt.ago(Double(age), zh: zh))").fixedSize()
                    }
                    if let at = wf.progressAt {
                        Text("\(zh ? "步数变化" : "Step Δ") \(Fmt.stamp(at))").fixedSize()
                    }
                }
            }
            if !children.isEmpty {
                ProcessListTable(rows: children, fullCommand: fullCommands.contains(wf.id), zh: zh, compact: width < 620)
            }
        }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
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
        let layout = width < 740 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 4) {
            layout {
                HStack {
                    Text(row.name).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(row.name)
                    Spacer()
                    WorkflowStatus(status: row.status, zh: zh)
                        .frame(width: 94, alignment: .leading)
                }
                HStack(spacing: width < 740 ? 10 : 18) {
                    Text((row.totalSteps ?? 0) > 0 ? "\(row.finishedSteps ?? 0) / \(row.totalSteps ?? 0)" : "—")
                        .frame(width: 82, alignment: .trailing)
                    if width < 740 { Spacer(minLength: 0) }
                    Text("\(zh ? "峰值" : "Peak") \(Fmt.cores(row.peakCores))c · \(Fmt.rss(row.peakRssGb))")
                        .frame(width: 164, alignment: .trailing)
                    Text(Fmt.fullStamp(row.ended)).frame(width: 114, alignment: .trailing)
                }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
            }

            if row.status != "completed", let err = row.errorSummary, !err.isEmpty {
                Text(err)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(row.status == "failed" ? LFGN.danger : LFGN.label)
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

            if rows.count > 5 {
                ScrollView {
                    LazyVStack(spacing: 0) { processRows(layout) }
                }.frame(maxHeight: 280)
            } else {
                processRows(layout)
            }
        }
    }

    private func processRows(_ layout: AnyLayout) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, proc in
            layout {
                HStack(spacing: 10) {
                    Text(String(proc.pid))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(LFGN.label)
                        .frame(width: 64, alignment: .leading)
                    if compact { Spacer(minLength: 0) }

                    Text(Fmt.cores(proc.cores))
                        .font(.system(size: 13).monospacedDigit().weight(.medium))
                        .foregroundStyle(LFGN.ink)
                        .frame(width: 64, alignment: .trailing)

                    Text(Fmt.rss(proc.rssGb))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(LFGN.ink)
                        .frame(width: 72, alignment: .trailing)

                    Text(Fmt.duration(proc.etimes.map(Double.init), zh: zh, compact: true))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(LFGN.label)
                        .frame(width: 70, alignment: .trailing)
                }

                HStack(alignment: .top, spacing: 10) {
                    Text(fullCommand ? proc.args : proc.commandPreview)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(LFGN.secondary)
                        .lineLimit(fullCommand ? nil : 1).truncationMode(.tail)
                        .help(proc.args)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    CopyCommand(command: proc.args, zh: zh)
                }
            }
            .padding(.horizontal, 8)
            .foregroundStyle(LFGN.ink)
            .padding(.vertical, 9)
            .background(idx.isMultiple(of: 2) ? Color.clear : LFGN.paper.opacity(0.6))
        }
    }
}

private struct CopyCommand: View {
    let command: String
    let zh: Bool
    @State private var copied: UUID?

    var body: some View {
        let title = copied == nil ? (zh ? "复制完整命令" : "Copy full command") : (zh ? "已复制" : "Copied")
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(command, forType: .string) ? UUID() : nil
        } label: {
            Image(systemName: copied == nil ? "doc.on.doc" : "checkmark")
                .font(.system(size: 12))
                .foregroundStyle(copied == nil ? LFGN.controlLine : LFGN.online)
                .frame(width: 18, height: 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).help(title)
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.4)); copied = nil } catch {}
        }
    }
}
