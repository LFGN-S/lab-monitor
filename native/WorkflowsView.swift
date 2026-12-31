import SwiftUI
import AppKit

struct WorkflowsView: View {
    @Bindable var store: MonitorStore
    let width: CGFloat

    @Binding var inspection: RowInspection
    @State private var visibleWorkflow: WorkflowInfo.ID?
    @State private var showAllProcesses = false
    @State private var liveQuery = ""
    @State private var dates = CalendarRange(first: Date(), last: Date())
    @State private var showDates = false
    private let resultInset: CGFloat = 16
    private var zh: Bool { store.zh }
    private var current: Bool { store.taskView == .current }
    private var query: String { liveQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchText: Binding<String> {
        current ? $liveQuery : Binding(get: { store.historyQuery }, set: store.searchHistory)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                StatusBanner(store: store)
                heading
                if !current { historyToolbar }
            }
            .frame(maxWidth: 1200)
            .padding(.horizontal, LFGN.contentInset)
            .frame(maxWidth: .infinity)
            if current { live.opacity(store.isStale ? 0.72 : 1) }
            else { history }
        }
        .onChange(of: store.taskView) {
            closeSearch()
            if !current { inspection.refresh([]) }
        }
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var heading: some View {
        HStack(spacing: width < 500 ? 5 : 10) {
            Text(zh ? "任务" : "Tasks")
                .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink).fixedSize()
            Spacer(minLength: 0)
            MonitorPicker(selection: $store.taskView, options: TaskView.allCases.map {
                ($0, width < 500 && !zh && $0 == .history ? "History" : $0.label(zh))
            })
            if current, let tasks = store.currentTasks, showAllProcesses || tasks.other.contains(where: { !$0.active }) {
                processScope(tasks.other.count)
            }
            MonitorSearchField(current ? (zh ? "程序、工作流或 PID" : "Task or PID")
                                       : (zh ? "工作流名称" : "Workflow name"),
                               text: searchText, zh: zh)
                .id(store.taskView)
        }
    }

    private func closeSearch() {
        liveQuery = ""
        showAllProcesses = false
    }

    @ViewBuilder private var live: some View {
        if let snap = store.snapshot {
            let tasks = store.currentTasks ?? CurrentTasks(workflows: snap.prioritizedWorkflows, rows: [])
            let ids = tasks.workflows.map(\.id)
            let matches = tasks.workflows(matching: query)
            let others = tasks.processes(matching: query, showAll: showAllProcesses)
            StableScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !matches.isEmpty {
                        WorkflowHeading(summary: WorkflowSummary(matches), zh: zh) { status in
                            if let id = inspection.nextIssue(status, in: matches) {
                                reveal(id, in: tasks.workflows)
                            }
                        }
                        .padding(.horizontal, LFGN.sectionInset)
                        ForEach(inspection.rows(matches)) { wf in
                            workflowCard(wf, members: tasks.members[wf.id] ?? [], ids: ids).id(wf.id)
                        }
                    }
                    if store.processError {
                        Button(zh ? "进程信息不可用，重试" : "Processes unavailable. Retry") {
                            store.requestProcesses()
                        }
                    } else if store.currentTasks == nil {
                        if !store.isStale { ProgressView().controlSize(.small) }
                    } else if !others.isEmpty {
                        HStack(spacing: 10) {
                            Text(zh ? "独立进程" : "Processes")
                                .font(.system(size: 14, weight: .semibold))
                            Text(!query.isEmpty || showAllProcesses ? String(others.count) :
                                    (zh ? "\(others.count) 个活跃" : "\(others.count) active"))
                                .font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.label)
                            Spacer()
                        }.padding(.horizontal, LFGN.sectionInset).padding(.top, matches.isEmpty ? 0 : 8)
                        NativeCard(padding: 0) {
                            ProcessTable(rows: others, width: width, zh: zh)
                        }
                    } else if matches.isEmpty {
                        Text(query.isEmpty ? (zh ? "暂无活跃任务" : "No active tasks")
                                           : (zh ? "没有匹配的任务" : "No matching tasks"))
                            .foregroundStyle(LFGN.label).padding(.vertical, 12)
                    }
                    if query.isEmpty {
                        if let error = store.historyError {
                            Text(error).font(.system(size: 12)).foregroundStyle(LFGN.danger)
                        } else if !store.recentWorkflows.isEmpty {
                            HStack {
                                Text(zh ? "最近工作流" : "Recent workflows")
                                    .font(.system(size: 14, weight: .semibold))
                                    .padding(.leading, LFGN.sectionInset)
                                Spacer()
                                Button { store.showResults() } label: {
                                    HStack(spacing: 5) {
                                        Text(zh ? "查看全部" : "View all")
                                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                                    }
                                    .font(.system(size: 12))
                                    .padding(.trailing, LFGN.sectionInset)
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).foregroundStyle(LFGN.label)
                            }.padding(.top, 8)
                            workflowTable(store.recentWorkflows)
                        }
                    }
                }
                .scrollTargetLayout()
                .frame(maxWidth: 1200)
                .padding(.bottom, 20)
            }
            .scrollPosition(id: $visibleWorkflow, anchor: .top)
            .onChange(of: ids, initial: true) { inspection.refresh(ids) }
            .onChange(of: store.workflowTarget, initial: true) {
                guard let id = store.workflowTarget else { return }
                closeSearch()
                reveal(id, in: snap.prioritizedWorkflows)
                store.finishReveal()
            }
        } else if store.isConnecting { ProgressView() }
    }

    private func processScope(_ count: Int) -> some View {
        let action = showAllProcesses ? (zh ? "仅活跃" : "Active only") :
            (zh ? "全部独立进程" : "All independent processes")
        return Button {
            showAllProcesses.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet").fontWeight(.medium)
                if width >= 610 { Text(zh ? "进程" : "Processes") }
                if width >= 500 { Text(String(count)).monospacedDigit() }
            }
            .font(.system(size: 12)).lineLimit(1)
            .foregroundStyle(showAllProcesses ? LFGN.ink : LFGN.secondary)
            .padding(.horizontal, 9).frame(height: 28)
            .background(showAllProcesses ? LFGN.selection : LFGN.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(LFGN.line))
            .contentShape(Rectangle())
        }
        .fixedSize().buttonStyle(.plain)
        .disabled(!query.isEmpty)
        .help(action).accessibilityLabel("\(action) (\(count))")
        .accessibilityAddTraits(showAllProcesses ? .isSelected : [])
    }

    private func reveal(_ id: String, in active: [WorkflowInfo]) {
        guard let workflow = active.first(where: { $0.id == id }) else { return }
        inspection.refresh([])
        inspection.reveal(workflow, in: active.map(\.id))
        Task { @MainActor in
            await Task.yield()
            if inspection.expanded.contains(id) { visibleWorkflow = id }
        }
    }

    private func workflowCard(_ wf: WorkflowInfo, members: [LiveProcess], ids: [String]) -> some View {
        let compact = width < 685
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                             : AnyLayout(HStackLayout(spacing: 22))
        return NativeCard(leftAccent: wf.hasWarning ? LFGN.warning : nil, padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button { inspection.reveal(wf, in: ids) } label: {
                    layout {
                        WorkflowName(wf: wf, zh: zh)
                        HStack(spacing: compact ? 18 : 24) {
                            WorkflowProgress(wf: wf, zh: zh)
                                .frame(width: compact ? nil : min(255, width * 0.28))
                                .frame(maxWidth: compact ? .infinity : nil)
                            VStack(alignment: .trailing, spacing: 4) {
                                Text("\(Fmt.cpuUsage(wf.cores, zh: zh)) · \(Fmt.rss(wf.rssGb)) RSS")
                                Text((zh ? "已运行 " : "Elapsed ") + Fmt.duration(wf.elapsedS, zh: zh))
                                    .foregroundStyle(LFGN.label)
                            }
                            .lineLimit(1).minimumScaleFactor(0.82)
                            .frame(width: compact ? 166 : 190, alignment: .trailing)
                        }.font(.system(size: 12).monospacedDigit())
                    }
                }
                .buttonStyle(WorkflowLinkStyle())
                .accessibilityHint(zh ? "查看工作流详情" : "Show workflow details")
                if !query.isEmpty && !wf.matches(query) {
                    ProcessTable(rows: members.filter { $0.matches(query) }, width: width, zh: zh)
                }
            }
        }
    }

    // MARK: - Local workflow results

    private var historyFilters: some View {
        HStack(spacing: 8) {
            MonitorPicker(selection: Binding(get: { store.taskFilter }, set: { store.tasks(status: $0) }),
                          options: [("all", zh ? "全部" : "All"), ("completed", zh ? "已完成" : "Completed"),
                                    ("failed", zh ? "失败" : "Failed"), ("interrupted", zh ? "已中断" : "Interrupted"),
                                    ("unknown", zh ? "未知" : "Unknown")], inline: true)
            Button {
                dates = store.taskDates ?? CalendarRange(first: Date(), last: Date())
                showDates = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                    if let range = store.taskDates, width >= 600 {
                        Text(Fmt.archiveDay(range.first) + " – " + Fmt.archiveDay(range.last))
                            .font(.system(size: 12).monospacedDigit())
                    }
                }
                .foregroundStyle(LFGN.series)
                .padding(.horizontal, 10)
                .frame(minWidth: 34, minHeight: 26)
                .background(LFGN.series.opacity(store.taskDates == nil ? 0.07 : 0.14), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(zh ? "筛选日期" : "Filter dates")
            .help(zh ? "筛选日期" : "Filter dates")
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
    }

    private var historyToolbar: some View {
        let page = store.workflowPage
        let wrap = width - LFGN.sectionInset < (store.taskDates != nil && width >= 600 ? 810 : 624)
        return VStack(alignment: .trailing, spacing: 8) {
            if wrap { historyFilters }
            HStack(spacing: 10) {
                if let page {
                    Text(zh ? "\(page.total) 条记录" : page.total == 1 ? "1 result" : "\(page.total) results")
                        .monospacedDigit().fixedSize().padding(.leading, LFGN.sectionInset)
                        .help(zh ? "最后运行时间至首次发现结束时间" :
                              "Last seen running to first observed end.")
                }
                Spacer(minLength: 0)
                if let range = store.taskDates, width < 600 {
                    Text(Fmt.archiveDay(range.first) + " – " + Fmt.archiveDay(range.last)).monospacedDigit()
                }
                if let page, page.pageCount > 1 {
                    Pagination(page: page.page, count: page.pageCount, busy: store.loadingHistory, zh: zh) {
                        store.tasks(status: page.status, page: $0)
                    }
                    if !wrap { Divider().frame(height: 16) }
                }
                if !wrap { historyFilters }
            }.font(.system(size: 12)).foregroundStyle(LFGN.label).frame(minHeight: 26)
            if store.outcomeTargets != nil || store.notifiedRuns != nil {
                Button(zh ? "仅显示通知中的工作流  ×" : "Only outcomes from this notification  ×") { store.showResults() }
                    .padding(.trailing, LFGN.sectionInset)
            }
        }
    }

    private var history: some View {
        ScrollViewReader { reader in
            StableScrollView {
                VStack(spacing: 0) {
                    if let err = store.historyError { Text(err).foregroundStyle(LFGN.danger).padding(.bottom, 10) }
                    if let page = store.workflowPage {
                        workflowTable(page.rows)
                    } else if store.loadingHistory {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.bottom, 20)
                .frame(maxWidth: 1200)
                .id("history-top")
            }
            .onChange(of: store.workflowPage?.page) { reader.scrollTo("history-top", anchor: .top) }
            .onChange(of: store.taskFilter) { reader.scrollTo("history-top", anchor: .top) }
            .onChange(of: store.taskDates) { reader.scrollTo("history-top", anchor: .top) }
            .onChange(of: store.historyQuery) { reader.scrollTo("history-top", anchor: .top) }
        }
    }

    private func workflowTable(_ rows: [RecentWorkflow]) -> some View {
        let compact = width < 755
        let interval = !current && width >= 915
        let timeWidth: CGFloat = interval ? 238 : 122
        return NativeCard(padding: 0) {
            if rows.isEmpty {
                Text(zh ? "无匹配记录" : "No matching workflows").padding(16)
            } else {
                LazyVStack(spacing: 0) {
                    if !compact {
                        HStack(spacing: 12) {
                            Text(zh ? "工作流" : "Workflow").frame(maxWidth: .infinity, alignment: .leading)
                            Text(zh ? "状态" : "Status").frame(width: 98, alignment: .leading)
                            Text(zh ? "步数" : "Steps").frame(width: 84, alignment: .trailing)
                            Text(zh ? "峰值 CPU · RSS" : "Peak CPU · RSS").frame(width: 138, alignment: .trailing)
                            Text(interval ? (zh ? "结束区间" : "End interval") : (zh ? "记录时间" : "Observed"))
                                .frame(width: timeWidth, alignment: .trailing)
                                .help(zh ? "最后一次看到运行到首次发现结束的区间。" : "Last seen running to first observed end.")
                        }.font(.system(size: 12, weight: .medium)).foregroundStyle(LFGN.label)
                            .padding(.horizontal, resultInset).frame(height: 34).background(LFGN.paper.opacity(0.7))
                        Divider()
                    }
                    ForEach(rows) { row in
                        let time = interval ? row.endLabel(zh) : Fmt.fullStamp(row.ended)
                        VStack(alignment: .leading, spacing: 4) {
                            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) :
                                                   AnyLayout(HStackLayout(spacing: 12))
                            layout {
                                HStack(spacing: 12) {
                                    Text(row.name).font(.system(size: 13, weight: .medium))
                                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(row.name)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    WorkflowStatus(status: row.status, zh: zh).frame(width: 98, alignment: .leading)
                                }
                                HStack(spacing: 12) {
                                    Text(row.totalSteps.map { "\(row.finishedSteps.map(String.init) ?? "—") / \($0)" } ?? "—")
                                        .frame(width: 84, alignment: compact ? .leading : .trailing)
                                    if compact { Spacer(minLength: 0) }
                                    Text("\(Fmt.cores(row.peakCores))c · \(Fmt.rss(row.peakRssGb))")
                                        .frame(width: 138, alignment: .trailing)
                                    Text(time).frame(width: timeWidth, alignment: .trailing).help(row.endLabel(zh))
                                }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
                                    .lineLimit(1).minimumScaleFactor(0.85)
                            }
                            if row.status != "completed", let err = row.errorSummary, !err.isEmpty {
                                Text(err).font(.system(size: 12))
                                    .foregroundStyle(row.status == "failed" ? LFGN.danger : LFGN.label)
                                    .textSelection(.enabled)
                            }
                        }.padding(.horizontal, resultInset).padding(.vertical, 8).frame(minHeight: 40)
                        if row.id != rows.last?.id { Divider().padding(.horizontal, resultInset) }
                    }
                }
            }
        }
    }
}

private struct WorkflowLinkStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.foregroundStyle(LFGN.ink)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovered ? LFGN.series : LFGN.controlLine)
                .accessibilityHidden(true)
        }
        .padding(14)
        .background(LFGN.series.opacity(configuration.isPressed ? 0.10 : hovered ? 0.05 : 0),
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct WorkflowProgress: View {
    let wf: WorkflowInfo
    let zh: Bool

    var body: some View {
        let color = wf.previousProgress == true ? LFGN.muted : LFGN.ink
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Text(wf.steps(zh)).frame(maxWidth: .infinity, alignment: .leading)
                if let value = wf.progressLabel { Text(value).fixedSize() }
            }
            if let pct = wf.progressPct { ResourceBar(percent: pct, color: color, height: 5) }
        }
        .font(.system(size: 12).monospacedDigit()).foregroundStyle(color)
        .lineLimit(1).minimumScaleFactor(0.82)
    }
}

private struct WorkflowName: View {
    let wf: WorkflowInfo
    let zh: Bool

    var body: some View {
        let rule = wf.ruleText(failed: wf.status == "error", detail: false)
        return VStack(alignment: .leading, spacing: 5) {
            let title = Text(wf.name).font(.system(size: 14, weight: .semibold))
                .lineLimit(1).truncationMode(.middle).help(wf.name)
            if let gpu = wf.gpuLabel {
                let reading = Text(gpu).font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { title; reading }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { title; reading }
                }
            } else {
                title
            }
            HStack(spacing: 8) {
                WorkflowStatus(status: wf.status, zh: zh)
                if wf.status == "stalled" {
                    Text((zh ? "日志静默 " : "Log quiet for ") + Fmt.duration(wf.logAgeS.map(Double.init), zh: zh))
                } else if let text = rule ?? wf.errorSummary, !text.isEmpty {
                    Text(text).lineLimit(1).truncationMode(.middle).help(text)
                }
            }.font(.system(size: 12)).foregroundStyle(LFGN.label)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkflowInspector: View {
    let store: MonitorStore
    let workflow: WorkflowInfo
    let dismiss: () -> Void
    private var zh: Bool { store.zh }
    @FocusState private var doneFocused: Bool

    var body: some View {
        GeometryReader { area in
            let panelWidth = min(780, max(0, area.size.width - 48))
            let heightLimit = min(720, floor(area.size.height * 0.82))
            ZStack {
                // Only the backdrop dismisses. A click must never reach a row below it.
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture(perform: dismiss)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 18) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(workflow.name).font(.system(size: 15, weight: .semibold))
                                .lineLimit(1).truncationMode(.middle).help(workflow.name)
                            HStack(spacing: 10) {
                                WorkflowStatus(status: workflow.status, zh: zh)
                                Text("PID \(String(workflow.pid))")
                                Text(Fmt.duration(workflow.elapsedS, zh: zh))
                                if let gpu = workflow.gpuLabel { Text(gpu).help(gpu) }
                            }
                            .lineLimit(1).font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if workflow.totalSteps != nil {
                            WorkflowProgress(wf: workflow, zh: zh).frame(width: min(216, panelWidth * 0.29))
                        }
                        Button(action: dismiss) {
                            Text(zh ? "完成" : "Done")
                                .foregroundStyle(LFGN.series)
                                .padding(.horizontal, 12).frame(height: 26)
                                .background(LFGN.series.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                        .focused($doneFocused).focusEffectDisabled()
                        .overlay {
                            if doneFocused {
                                RoundedRectangle(cornerRadius: 6).strokeBorder(LFGN.series, lineWidth: 1.5)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, LFGN.contentInset)
                    Divider().padding(.horizontal, LFGN.contentInset)
                    StableScrollView(fitHeight: true) {
                        VStack(alignment: .leading, spacing: 14) {
                            workflowDetails(workflow)
                            if let rows = store.currentTasks?.members[workflow.id], !rows.isEmpty {
                                ProcessTable(rows: rows, width: panelWidth - 2 * LFGN.contentInset, zh: zh)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 16)
                .frame(width: panelWidth)
                .modifier(InspectorFocus())
                .background {
                    RoundedRectangle(cornerRadius: 14).fill(LFGN.surface)
                        .shadow(color: .black.opacity(0.2), radius: 18, y: 6)
                }
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(LFGN.line, lineWidth: 0.75))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .frame(maxHeight: heightLimit)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func workflowDetails(_ wf: WorkflowInfo) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                MicroStat(label: "CPU", value: Fmt.cpuUsage(wf.cores, zh: zh))
                Spacer()
                MicroStat(label: "RSS", value: Fmt.rss(wf.rssGb))
                Spacer()
                MicroStat(label: zh ? "进程数" : "Processes", value: wf.procCount.map(String.init) ?? "—")
                Spacer()
                MicroStat(label: zh ? "日志更新" : "Log updated",
                          value: wf.logAgeS.map { Fmt.ago(Double($0), zh: zh) } ?? "—")
                Spacer()
                MicroStat(label: zh ? "最近进度" : "Last progress",
                          value: wf.progressAt.map { Fmt.stamp($0) } ?? "—")
            }
            .padding(.bottom, 3)
            Divider().padding(.bottom, 3)
            RuleDetails(wf: wf, failed: false, zh: zh)
            RuleDetails(wf: wf, failed: true, zh: zh)
            if let cwd = wf.cwd, !cwd.isEmpty { pathRow(zh ? "工作目录" : "Directory", cwd) }
            pathRow(zh ? "日志" : "Log", wf.logFile, display: wf.logDisplayPath)
        }.font(.system(size: 12)).foregroundStyle(LFGN.label)
    }

    private func pathRow(_ label: String, _ path: String?, display: String? = nil) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 78, alignment: .leading)
            if let path, !path.isEmpty {
                Text(display ?? path).lineLimit(1).truncationMode(.middle).help(path).textSelection(.enabled)
                    .foregroundStyle(LFGN.secondary).frame(maxWidth: .infinity, alignment: .leading)
                CopyCommand(command: path, zh: zh, label: (zh ? "复制" : "Copy ") + label)
            } else {
                Text("—")
            }
        }
    }
}

private struct RuleDetails: View {
    let wf: WorkflowInfo
    let failed: Bool
    let zh: Bool
    @State private var expanded = false

    var body: some View {
        let jobs = (failed ? wf.failedJobs : wf.runningJobs) ?? [:]
        let label = failed ? (zh ? "报错规则" : "Failed rules") : (zh ? "活跃规则" : "Active rules")
        let fallback = failed ? wf.errorSummary : wf.rules?.joined(separator: "  ·  ")
        if !jobs.isEmpty || fallback?.isEmpty == false {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).frame(width: 78, alignment: .leading)
                    .foregroundStyle(failed ? LFGN.warning : LFGN.label)
                if jobs.count > 1 || jobs.values.contains(where: { $0.count > 2 }) {
                    let names = jobs.keys.sorted()
                    let count = jobs.values.reduce(0) { $0 + $1.count }
                    VStack(alignment: .leading, spacing: 6) {
                        Button { expanded.toggle() } label: {
                            HStack(spacing: 6) {
                                Text(names.joined(separator: "  ·  ")).lineLimit(1).truncationMode(.middle)
                                    .fontWeight(.medium)
                                Spacer(minLength: 0)
                                if jobs.values.contains(where: \.isEmpty) {
                                    Text(zh ? "\(names.count) 条规则" : "\(names.count) rules")
                                } else {
                                    Text(zh ? "\(count) 个作业" : "\(count) jobs")
                                }
                                DisclosureArrow(open: expanded)
                            }.frame(height: 16).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(expanded ? (zh ? "已展开" : "Expanded") : (zh ? "已折叠" : "Collapsed"))
                        if expanded {
                            ForEach(names, id: \.self) { name in
                                let ids = (jobs[name] ?? []).map { "#\($0)" }.joined(separator: ", ")
                                Text(names.count == 1 ? ids : "\(name)  \(ids)")
                                    .font(.system(size: 12, design: .monospaced))
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                    }
                } else if let text = wf.ruleText(failed: failed, detail: true) ?? fallback {
                    Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            .foregroundStyle(failed ? LFGN.warning : LFGN.secondary)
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
        HStack(spacing: 4) {
            Button { select(page - 1) } label: { Image(systemName: "chevron.left").frame(width: 24, height: 26) }
                .disabled(page == 0).accessibilityLabel(zh ? "上一页" : "Previous page")
            Text("\(page + 1) / \(count)").monospacedDigit()
            Button { select(page + 1) } label: { Image(systemName: "chevron.right").frame(width: 24, height: 26) }
                .disabled(page + 1 >= count).accessibilityLabel(zh ? "下一页" : "Next page")
        }.buttonStyle(.borderless).fixedSize().disabled(busy)
    }
}

// A single selection keeps the order stable while the command popover is open.
private struct ProcessTable: View {
    let rows: [LiveProcess]
    let width: CGFloat
    let zh: Bool

    @State private var sort: ProcessSort = .cores
    @State private var ascending = false
    @State private var inspection = RowInspection()

    private var compact: Bool { width < 620 }

    var body: some View {
        let gpu = rows.contains { !$0.devices.isEmpty }
        let readingWidth = gpu ? 80.0 : min(114, max(80, width * 0.15))
        let sorted = sort.sorted(rows, ascending: ascending)
        let ids = sorted.map(\.id)
        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
            Section {
                ForEach(inspection.rows(sorted)) { row in
                    Divider()
                    Button {
                        inspection.refresh([])
                        inspection.toggle(row.id, in: ids)
                    } label: { process(row, gpu: gpu, readingWidth: readingWidth) }
                        .buttonStyle(.plain)
                        .accessibilityHint(zh ? "查看完整命令" : "Show full command")
                        .popover(isPresented: Binding(get: { inspection.expanded.contains(row.id) }, set: { open in
                            if !open && inspection.expanded.contains(row.id) { inspection.refresh([]) }
                        })) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("PID \(String(row.pid))").fontWeight(.medium)
                                    Text(row.stat ?? "—").foregroundStyle(LFGN.label)
                                        .help(zh ? "进程状态" : "Process state")
                                    Spacer()
                                    if let args = row.args, !args.isEmpty { CopyCommand(command: args, zh: zh) }
                                }
                                .padding(.horizontal, LFGN.contentInset)
                                StableScrollView(fitHeight: true) {
                                    Text(row.args.flatMap { $0.isEmpty ? nil : $0 } ?? row.shortCmd)
                                        .font(.system(size: 12, design: .monospaced))
                                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
                                    .modifier(InspectorFocus())
                            }.padding(.vertical, 14).frame(width: min(500, width - 24))
                        }
                }
            } header: {
                HStack(spacing: 9) {
                    if !compact { Text(zh ? "程序" : "Process") }
                    Spacer(minLength: 0)
                    if !compact { Text("PID").frame(width: 70, alignment: .trailing) }
                    header(zh ? "CPU 核" : "CPU cores", .cores, readingWidth)
                    header("RSS", .rss, readingWidth)
                    if gpu { header(zh ? "GPU / 显存" : "GPU / VRAM", .vram, 128) }
                    header(zh ? "已运行" : "Elapsed", .elapsed, readingWidth)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(LFGN.surfaceSub)
                .font(.system(size: 12)).foregroundStyle(LFGN.label)
            }
        }
        .onChange(of: ids) { inspection.refresh(ids) }
        .onChange(of: gpu) {
            if !gpu && sort == .vram { sort = .cores; ascending = false }
        }
    }

    private func header(_ title: String, _ key: ProcessSort, _ size: CGFloat) -> some View {
        Button {
            ascending = sort == key && !ascending
            sort = key
            inspection.reorder(sort.sorted(rows, ascending: ascending).map(\.id))
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == key {
                    Image(systemName: ascending ? "arrow.up" : "arrow.down").font(.system(size: 10))
                }
            }.foregroundStyle(sort == key ? LFGN.ink : LFGN.label)
                .frame(width: size, alignment: .trailing).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func process(_ p: LiveProcess, gpu: Bool, readingWidth: CGFloat) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                             : AnyLayout(HStackLayout(spacing: 9))
        return layout {
            HStack(spacing: 9) {
                Text(p.shortCmd).lineLimit(1).truncationMode(.middle).fontWeight(.medium).help(p.shortCmd)
                Spacer(minLength: 0)
                Text((compact ? "PID " : "") + String(p.pid))
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
                    .frame(width: compact ? nil : 70, alignment: .trailing)
            }
            HStack(spacing: 9) {
                if compact { Spacer(minLength: 0) }
                Text(Fmt.cores(p.cores)).frame(width: readingWidth, alignment: .trailing)
                Text(Fmt.rss(p.rssGb)).frame(width: readingWidth, alignment: .trailing)
                if gpu {
                    VStack(alignment: .trailing, spacing: 2) {
                        if p.devices.isEmpty { Text("—").foregroundStyle(LFGN.label) }
                        ForEach(p.cards, id: \.index) { card in
                            Text("GPU \(card.index) · \(Fmt.mib(card.mib))")
                        }
                    }.frame(width: 128, alignment: .trailing)
                }
                Text(Fmt.duration(p.etimes.map(Double.init), zh: zh, compact: true))
                    .frame(width: readingWidth, alignment: .trailing)
            }.lineLimit(1).minimumScaleFactor(0.88)
        }
        .foregroundStyle(LFGN.ink).font(.system(size: 13).monospacedDigit())
        .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
    }
}
