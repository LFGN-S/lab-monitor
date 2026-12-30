import SwiftUI
import AppKit

struct WorkflowsView: View {
    @Bindable var store: MonitorStore
    let width: CGFloat

    @State private var inspection = WorkflowInspection()
    @State private var visibleWorkflow: WorkflowInfo.ID?
    @State private var fullCommands: Set<WorkflowInfo.ID> = []
    @State private var dates = CalendarRange(first: Date(), last: Date())
    @State private var showDates = false
    private var activeIDs: [String] { store.snapshot?.workflows?.map(\.id) ?? [] }
    private var zh: Bool { store.zh }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StatusBanner(store: store)
            let title = HStack(spacing: 12) {
                Text(zh ? "任务" : "Tasks")
                    .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink)
                if let origin = store.processOrigin {
                    let name = origin.run == nil ? origin.section.title(zh: zh) : "Snakemake"
                    Button { store.returnFromProcesses() } label: {
                        Label((zh ? "返回" : "Back to ") + name, systemImage: "chevron.left")
                    }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(LFGN.series)
                }
            }.fixedSize()
            let tabs = MonitorPicker(selection: $store.taskView, options: TaskView.allCases.map { ($0, $0.label(zh)) })
            ViewThatFits(in: .horizontal) {
                HStack { title; Spacer(); tabs }
                VStack(alignment: .leading, spacing: 8) { title; tabs }
            }
            switch store.taskView {
            case .processes:
                LiveProcesses(store: store, width: width)
            case .snakemake:
                workflows.opacity(store.isStale ? 0.72 : 1)
            case .history:
                history
            }
        }
        .padding([.horizontal, .top], 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var workflows: some View {
        if let active = store.snapshot?.workflows, !active.isEmpty {
            WorkflowHeading(summary: store.workflowSummary, zh: zh, onIssue: { status in
                if let id = inspection.nextIssue(status, in: active) {
                    Task { await reveal(id) }
                }
            })
            ScrollView {
                activeSection(inspection.rows(active)).padding(.bottom, 20)
            }
            .scrollPosition(id: $visibleWorkflow, anchor: .top)
            .onChange(of: activeIDs, initial: true) { _, ids in
                inspection.refresh(ids)
                fullCommands.formIntersection(ids)
            }
            .task(id: store.workflowTarget) {
                if let id = store.workflowTarget { await reveal(id) }
            }
        } else if store.snapshot != nil {
            ContentUnavailableView(zh ? "没有活跃的 Snakemake 工作流" : "No active Snakemake workflows",
                                   systemImage: "point.3.connected.trianglepath.dotted")
        } else if store.isConnecting { ProgressView() }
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
                        let prefix = wf.previousProgress == true ? (zh ? "上次确认 " : "Last seen ") : ""
                        Text("\(prefix)\(wf.finishedSteps ?? 0) / \(wf.totalSteps ?? 0) \(zh ? "步" : "steps") · \(Fmt.pct(wf.effectiveProgressPct))")
                            .fixedSize()
                    } else {
                        Text(wf.totalSteps.map { "— / \($0)" } ?? (zh ? "暂无步数进度" : "Step count unavailable"))
                            .foregroundStyle(LFGN.label)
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
                                (zh ? "进程详情" : "Process details") + (wf.childCount == 0 ? "" : " (\(wf.childCount))"))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 11))
                        }.font(.system(size: 13, weight: .medium))
                    }.buttonStyle(.bordered).fixedSize()
                }
                if wf.status == "stalled" || !(wf.gpuSlots ?? []).isEmpty {
                    let cards = (wf.gpuSlots ?? []).map { "GPU \($0)" }.joined(separator: ", ")
                    let quiet = wf.status == "stalled" ?
                        (zh ? "CPU < 0.05 核，日志静默 " : "CPU < 0.05 cores, log quiet for ") +
                        Fmt.duration(wf.logAgeS.map(Double.init), zh: zh) : ""
                    let gpu = cards.isEmpty ? "" : (zh ? "关联 " : "Linked to ") + cards
                    Text([quiet, gpu].filter { !$0.isEmpty }.joined(separator:" · "))
                        .font(.system(size: 12)).foregroundStyle(LFGN.label)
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
                    CopyCommand(command: cwd, zh: zh, label: zh ? "复制工作目录" : "Copy working directory")
                }
                if !children.isEmpty {
                    Spacer(minLength: 0)
                    Toggle(zh ? "完整命令" : "Full commands", isOn: Binding(
                        get: { fullCommands.contains(wf.id) },
                        set: { if $0 { fullCommands.insert(wf.id) } else { fullCommands.remove(wf.id) } }
                    )).toggleStyle(.switch).controlSize(.mini).fixedSize()
                }
            }
            HStack(spacing: 8) {
                if let log = wf.logFile, !log.isEmpty {
                    Text(log).lineLimit(1).truncationMode(.middle).help(log).textSelection(.enabled)
                    CopyCommand(command: log, zh: zh, label: zh ? "复制日志路径" : "Copy log path")
                } else {
                    Text(zh ? "日志路径不可用" : "Log path unavailable")
                }
                Spacer(minLength: 0)
                Button(zh ? "关联进程  ›" : "Related processes  ›") {
                    store.openProcesses(owner: .mine, workflow: wf)
                }.buttonStyle(.plain).foregroundStyle(LFGN.series).fixedSize()
            }
            if !children.isEmpty || wf.logAgeS != nil || wf.progressAt != nil {
                HStack(spacing: 10) {
                    if !children.isEmpty {
                        let summary = groupedProcessSummary(children)
                        Text("\(children.count) / \(wf.childCount) · " + summary).lineLimit(1).help(summary)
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

    // MARK: - Local workflow results

    @ViewBuilder private var history: some View {
        let query = TextField(zh ? "搜索工作流…" : "Search workflows…",
                              text: Binding(get: { store.historyQuery }, set: store.searchHistory))
            .textFieldStyle(.roundedBorder).frame(minWidth: 108, maxWidth: 280)
        let filters = HStack(spacing: 10) {
            Picker(zh ? "结果" : "Result", selection: Binding(get: { store.taskFilter }, set: { store.tasks(status: $0) })) {
                Text(zh ? "全部结果" : "All outcomes").tag("all")
                Text(zh ? "已完成" : "Completed").tag("completed")
                Text(zh ? "失败" : "Failed").tag("failed")
                Text(zh ? "已中断" : "Interrupted").tag("interrupted")
                Text(zh ? "未知" : "Unknown").tag("unknown")
            }.labelsHidden().fixedSize()
            Button {
                dates = store.taskDates ?? CalendarRange(first: Date(), last: Date())
                showDates = true
            } label: {
                Label(store.taskDates.map { Fmt.archiveDay($0.first) + " – " + Fmt.archiveDay($0.last) }
                      ?? (zh ? "所有日期" : "All dates"), systemImage: "calendar")
            }.fixedSize()
            .popover(isPresented: $showDates) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(zh ? "按发现结束的日期筛选" : "Filter by date the outcome was observed")
                    CalendarFields(dates: $dates, zh: zh)
                    HStack {
                        Button(zh ? "所有日期" : "All dates") { store.filterDates(nil); showDates = false }
                        Spacer()
                        Button(zh ? "应用" : "Apply") { store.filterDates(dates); showDates = false }
                            .disabled(!dates.valid).keyboardShortcut(.defaultAction)
                    }
                }.padding(16).frame(width: 330)
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack { query; Spacer(); filters }
            VStack(alignment: .leading, spacing: 8) { query; filters }
        }
        if store.outcomeTargets != nil || store.notifiedRuns != nil {
            Button(zh ? "仅显示通知中的任务  ×" : "Only outcomes from this notification  ×") { store.showResults() }
        }
        if let err = store.historyError { Text(err).foregroundStyle(LFGN.danger) }
        if let page = store.workflowPage {
            HStack(spacing: 12) {
                Text(zh ? "\(page.total) 条记录 · 结束区间或发现时间" :
                          "\(page.total) results · End interval or observation time")
                    .help(zh ? "从最后一次看到运行到首次发现结束。旧记录仅有发现时间。" :
                          "Last seen running to first observed end. Older records have only the observation time.")
                Spacer()
                Pagination(page: page.page, count: page.pageCount, busy: store.loadingHistory, zh: zh) {
                    store.tasks(status: page.status, page: $0)
                }
            }.font(.system(size: 12)).foregroundStyle(LFGN.label)
            ScrollView {
                NativeCard(padding: 0) {
                    if page.rows.isEmpty {
                        Text(zh ? "无匹配记录" : "No matching workflows").padding(16)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(page.rows) { row in
                                recentWorkflowRow(row)
                                if row.id != page.rows.last?.id { Divider().padding(.horizontal, 16) }
                            }
                        }
                    }
                }.padding(.bottom, 20)
            }.id(page.page)
        } else if store.loadingHistory { ProgressView() }
    }

    private func recentWorkflowRow(_ row: RecentWorkflow) -> some View {
        let zh = store.zh
        let layout = width < 866 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 4) {
            layout {
                HStack {
                    Text(row.name).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(row.name)
                    Spacer()
                    WorkflowStatus(status: row.status, zh: zh)
                        .frame(width: 94, alignment: .leading)
                }
                HStack(spacing: width < 866 ? 10 : 18) {
                    Text(row.totalSteps.map { "\(row.finishedSteps.map(String.init) ?? "—") / \($0)" } ?? "—")
                        .frame(width: 82, alignment: .trailing)
                    if width < 866 { Spacer(minLength: 0) }
                    Text("\(zh ? "峰值" : "Peak") \(Fmt.cores(row.peakCores))c · \(Fmt.rss(row.peakRssGb))")
                        .frame(width: 164, alignment: .trailing)
                    Text(row.endLabel(zh)).frame(minWidth: 176, alignment: .trailing)
                        .help(row.endLabel(zh))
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

            processRows(layout)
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
    var label: String?
    @State private var copied: UUID?

    var body: some View {
        let title = copied == nil ? (label ?? (zh ? "复制完整命令" : "Copy full command")) : (zh ? "已复制" : "Copied")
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

private struct Pagination: View {
    let page, count: Int
    let busy, zh: Bool
    let select: (Int) -> Void

    var body: some View {
        if count > 1 {
            HStack(spacing: 9) {
                Button { select(page - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(page == 0).accessibilityLabel(zh ? "上一页" : "Previous page")
                Text("\(page + 1) / \(count)").monospacedDigit()
                Button { select(page + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(page + 1 >= count).accessibilityLabel(zh ? "下一页" : "Next page")
            }.fixedSize().disabled(busy)
        }
    }
}

// Each row is one PID, including a single row for processes spanning devices.
private struct LiveProcesses: View {
    @Bindable var store: MonitorStore
    let width: CGFloat
    private var zh: Bool { store.zh }
    private var compact: Bool { width < 700 }
    private var filter: ProcessFilter { store.processFilter }
    private var cards: [GPUMetrics] { store.snapshot?.gpus ?? [] }
    private var gpuUnavailable: Bool {
        guard let id = filter.gpu else { return false }
        return id == "*" ? cards.isEmpty || cards.contains { $0.processCount == nil }
                         : cards.first { $0.uuid == id }?.processCount == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            filters
            if let name = filter.workflowName {
                Button {
                    store.processFilter.workflow = nil
                    store.processFilter.workflowName = nil
                } label: { Label(name, systemImage: "xmark.circle") }
                    .lineLimit(1).truncationMode(.middle).help(zh ? "清除工作流筛选" : "Clear workflow filter")
            }
            if store.processError {
                Button(zh ? "进程快照不可用，重新读取" : "Process snapshot unavailable. Reload") { store.followProcesses() }
            } else if let page = store.processPage {
                HStack(spacing: 10) {
                    Text(zh ? "\(page.total) 个进程 · \(Fmt.stamp(page.timestamp))" :
                              "\(page.total) \(page.total == 1 ? "process" : "processes") · \(Fmt.stamp(page.timestamp))")
                    if store.holdingProcesses {
                        Button(zh ? "返回实时" : "Resume live") { store.followProcesses() }
                            .help(zh ? "翻页或查看详情时保留当前快照" : "Paging or inspecting a row holds the current snapshot")
                    }
                    Spacer(minLength: 4)
                    Pagination(page: page.page, count: page.pageCount, busy: store.loadingProcesses, zh: zh) {
                        store.requestProcesses(page: $0)
                    }
                }.font(.system(size: 12)).foregroundStyle(LFGN.label)
                if gpuUnavailable {
                    Text(zh ? "部分显卡的计算进程不可用，列表可能不完整。" :
                              "Compute process data is unavailable for some devices. The list may be incomplete.")
                        .foregroundStyle(LFGN.warning).font(.system(size: 12))
                }
                ScrollView {
                    NativeCard(padding: 0) {
                        if page.rows.isEmpty {
                            Text(gpuUnavailable ? (zh ? "进程信息不可用" : "Process list unavailable")
                                 : (zh ? "当前筛选下没有可见进程" : "No visible processes match these filters"))
                                .font(.system(size: 13)).foregroundStyle(LFGN.label).padding(18)
                        } else {
                            LazyVStack(spacing: 0) {
                                if !compact { columns(nil).background(LFGN.paper.opacity(0.8)) }
                                ForEach(page.rows) { p in
                                    Divider().padding(.horizontal, 12)
                                    process(p)
                                }
                            }
                        }
                    }
                    Text(zh ? "每行对应一个 PID，包含等待中的进程。仅显示可见的计算进程显存，合计可能与整卡读数不同。" :
                         "One row per PID, including waiting processes. Visible compute memory may differ from device totals.")
                        .font(.system(size: 12)).foregroundStyle(LFGN.label)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                }.id(page.page).opacity(store.isStale ? 0.72 : 1)
            } else if store.loadingProcesses || store.isConnecting { ProgressView() }
        }
    }

    private var filters: some View {
        let pickers = HStack(spacing: 8) {
            Picker(zh ? "用户" : "User", selection: $store.processFilter.owner) {
                Text(zh ? "我的" : "Mine").tag(ProcessOwner.mine)
                Text(zh ? "全机可见" : "All visible").tag(ProcessOwner.all)
                ForEach(userNames, id: \.self) { name in Text(name).tag(ProcessOwner.user(name)) }
            }.frame(maxWidth: 144)
            Picker(zh ? "设备" : "Device", selection: $store.processFilter.gpu) {
                Text(zh ? "全部进程" : "All processes").tag(String?.none)
                Text(zh ? "所有 GPU" : "All GPUs").tag(Optional("*"))
                ForEach(cards) { card in
                    if let id = card.uuid { Text("GPU \(card.index)").tag(Optional(id)) }
                }
                if let id = filter.gpu, id != "*", !cards.contains(where: { $0.uuid == id }) {
                    Text(zh ? "设备不可用" : "Unavailable").tag(Optional(id))
                }
            }.frame(maxWidth: 142)
            Picker(zh ? "排序" : "Sort", selection: $store.processFilter.sort) {
                ForEach(ProcessSort.allCases, id: \.self) { field in Text(field.label(zh)).tag(field) }
            }.frame(maxWidth: 122)
            Button { store.processFilter.descending.toggle() } label: {
                Image(systemName: filter.descending ? "arrow.down" : "arrow.up")
            }.help(zh ? "反转排序" : "Reverse order").accessibilityLabel(zh ? "反转排序" : "Reverse order")
        }.labelsHidden()
        let search = TextField(zh ? "进程名、PID 或用户" : "Process, PID or user", text: $store.processFilter.query)
            .textFieldStyle(.roundedBorder)
        return Group {
            if width >= 640 { HStack(spacing: 12) { pickers; search } }
            else { VStack(alignment: .leading, spacing: 9) { pickers; search } }
        }
    }

    private var userNames: [String] {
        var values = Set(store.snapshot?.owners ?? [])
        if let me = store.snapshot?.user { values.remove(me) }
        if case .user(let selected) = filter.owner { values.insert(selected) }
        return values.sorted()
    }

    @ViewBuilder private func process(_ p: LiveProcess) -> some View {
        let expanded = store.inspectingProcess == p.id
        Button {
            if expanded {
                store.inspectingProcess = nil
                if !store.pagingProcesses { store.followProcesses() }
            }
            else { store.inspectingProcess = p.id }
        } label: {
            columns(p).background(expanded ? LFGN.selection : Color.clear).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if expanded {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text((zh ? "进程状态 " : "Process state ") + (p.stat ?? "—"))
                    if let wf = store.snapshot?.workflows?.first(where: { $0.id == p.workflow }) {
                        Button(wf.name + "  ›") { store.openWorkflow(wf.id) }
                            .lineLimit(1).buttonStyle(.plain).foregroundStyle(LFGN.series)
                    }
                }
                if p.cards.count > 1 && filter.gpu != nil && filter.gpu != "*" {
                    Text(p.cards.map { "GPU \($0.index) · \(Fmt.mib($0.mib))" }.joined(separator: "   /   "))
                }
                if p.user == store.snapshot?.user, !p.args.isEmpty {
                    HStack(alignment: .top) {
                        Text(p.args).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        CopyCommand(command: p.args, zh: zh)
                    }
                } else if p.user == nil {
                    Text(zh ? "未能从进程表确认归属。" : "Owner unavailable in the process table.")
                } else {
                    Text(zh ? "其他用户仅显示进程摘要。" : "Only a short process name is shown for other users.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .font(.system(size: 12)).foregroundStyle(LFGN.label)
        }
    }

    private func columns(_ p: LiveProcess?) -> some View {
        let name = VStack(alignment: .leading, spacing: 1) {
            Text(p?.shortCmd ?? (zh ? "进程 / PID" : "Process / PID"))
                .lineLimit(1).truncationMode(.middle).fontWeight(.medium).help(p?.shortCmd ?? "")
            if let p { Text("PID \(String(p.pid))").font(.system(size: 12)).foregroundStyle(LFGN.label) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        let owner = Text(p == nil ? (zh ? "用户" : "User") : (p?.user ?? "—"))
            .lineLimit(1).truncationMode(.middle).help(p?.user ?? "")
            .foregroundStyle(p?.user != nil && p?.user == store.snapshot?.user ? LFGN.series : LFGN.label)
        let cpu = Text(p == nil ? (zh ? "CPU 核" : "CPU cores") : (compact ? "CPU " : "") + Fmt.cores(p?.cores))
        let rss = Text(p == nil ? "RSS" : (compact ? "RSS " : "") + Fmt.rss(p?.rssGb))
        let elapsed = Text(p == nil ? (zh ? "已运行" : "Elapsed") :
                            Fmt.duration(p?.etimes.map(Double.init), zh: zh, compact: true))
        let devices = VStack(alignment: .trailing, spacing: 3) {
            if let p {
                if p.cards.isEmpty { Text("—").foregroundStyle(LFGN.label) }
                let shown = filter.gpu.flatMap { p.devices[$0] }.map { [$0] } ?? p.cards
                ForEach(shown, id: \.index) { card in
                    Text("GPU \(card.index) · \(Fmt.mib(card.mib))").foregroundStyle(LFGN.gpu(card.index))
                }
                if shown.count < p.cards.count {
                    let other = p.cards.count - 1
                    Text(zh ? "另用 \(other) 张卡" : "+ \(other) more \(other == 1 ? "GPU" : "GPUs")")
                        .font(.system(size: 11)).foregroundStyle(LFGN.label)
                }
            } else { Text(zh ? "设备 / 显存" : "Device / VRAM") }
        }
        return Group {
            if compact {
                VStack(spacing: 5) {
                    HStack { name; owner.frame(maxWidth: 105, alignment: .trailing); elapsed }
                    HStack { cpu; rss; Spacer(); devices }
                }
            } else {
                HStack(spacing: 10) {
                    name
                    owner.frame(width: 94, alignment: .trailing)
                    cpu.frame(width: 72, alignment: .trailing)
                    rss.frame(width: 79, alignment: .trailing)
                    devices.frame(width: 143, alignment: .trailing)
                    elapsed.frame(width: 77, alignment: .trailing)
                }
            }
        }
        .font(.system(size: p == nil ? 12 : 13).monospacedDigit())
        .foregroundStyle(p == nil ? LFGN.label : LFGN.ink)
        .padding(.horizontal, 13).padding(.vertical, p == nil ? 8 : 9)
    }
}
