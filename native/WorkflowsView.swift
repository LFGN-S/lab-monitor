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
    private var zh: Bool { store.zh }
    private var current: Bool { store.taskView == .current }
    private var query: String { liveQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchText: Binding<String> {
        current ? $liveQuery : Binding(get: { store.historyQuery }, set: store.searchHistory)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StatusBanner(store: store)
            if current {
                heading
                live.opacity(store.isStale ? 0.72 : 1)
            } else {
                history
            }
        }
        .onChange(of: store.taskView) {
            closeSearch()
            if !current { inspection.refresh([]) }
        }
        .frame(maxWidth: 1200, maxHeight: .infinity, alignment: .topLeading)
        .padding([.horizontal, .top], 20)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var heading: some View {
        HStack(spacing: width < 500 ? 5 : 10) {
            Text(zh ? "任务" : "Tasks")
                .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink).fixedSize()
            Spacer(minLength: 0)
            MonitorPicker(selection: $store.taskView, options: TaskView.allCases.map { ($0, $0.label(zh)) })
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !matches.isEmpty {
                        WorkflowHeading(summary: WorkflowSummary(matches), zh: zh) { status in
                            if let id = inspection.nextIssue(status, in: matches) {
                                reveal(id, in: tasks.workflows)
                            }
                        }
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
                            if query.isEmpty && (showAllProcesses || others.count < tasks.other.count) {
                                processScope(tasks.other.count)
                            }
                        }.padding(.top, matches.isEmpty ? 0 : 8)
                        NativeCard(padding: 0) {
                            ProcessTable(rows: others, width: width, zh: zh)
                        }
                    } else if matches.isEmpty || (query.isEmpty && !tasks.other.isEmpty) {
                        HStack {
                            if matches.isEmpty {
                                Text(query.isEmpty ? (zh ? "暂无活跃任务" : "No active tasks")
                                                   : (zh ? "没有匹配的任务" : "No matching tasks"))
                                    .foregroundStyle(LFGN.label)
                            }
                            Spacer()
                            if query.isEmpty && !tasks.other.isEmpty {
                                processScope(tasks.other.count, standalone: true)
                            }
                        }.padding(.vertical, matches.isEmpty ? 12 : 0)
                    }
                    if query.isEmpty {
                        if let error = store.historyError {
                            Text(error).font(.system(size: 12)).foregroundStyle(LFGN.danger)
                        } else if !store.recentWorkflows.isEmpty {
                            HStack {
                                Text(zh ? "最近工作流" : "Recent workflows")
                                    .font(.system(size: 18, design: .serif))
                                Spacer()
                                Button { store.showResults() } label: {
                                    HStack(spacing: 5) {
                                        Text(zh ? "查看全部" : "View all")
                                        Image(systemName: "chevron.right").font(.system(size: 11))
                                    }
                                }.buttonStyle(.plain).foregroundStyle(LFGN.label)
                            }.padding(.top, 8)
                            workflowTable(store.recentWorkflows)
                        }
                    }
                }
                .scrollTargetLayout()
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

    private func processScope(_ count: Int, standalone: Bool = false) -> some View {
        let all = standalone ? (zh ? "全部独立进程" : "All independent processes") : (zh ? "全部" : "Show all")
        return Button(showAllProcesses ? (zh ? "仅活跃" : "Active only") : "\(all) (\(count))") {
            showAllProcesses.toggle()
        }
        .buttonStyle(.plain).font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(LFGN.series)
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
        let compact = width < 660
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                             : AnyLayout(HStackLayout(spacing: 22))
        return NativeCard(leftAccent: wf.hasWarning ? LFGN.warning : nil, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Button { inspection.reveal(wf, in: ids) } label: {
                    layout {
                        WorkflowName(wf: wf, zh: zh)
                        HStack(spacing: compact ? 18 : 24) {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 6) {
                                    Text(wf.steps(zh))
                                    Spacer(minLength: 0)
                                    if let value = wf.progressLabel { Text(value).fixedSize() }
                                }.foregroundStyle(wf.previousProgress == true ? LFGN.muted : LFGN.ink)
                                if let pct = wf.progressPct {
                                    ResourceBar(percent: pct, color: wf.previousProgress == true ? LFGN.muted : LFGN.ink, height: 5)
                                }
                            }
                            .lineLimit(1).minimumScaleFactor(0.82)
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
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(LFGN.ink)
                .accessibilityHint(zh ? "查看工作流详情" : "Show workflow details")
                if !query.isEmpty && !wf.matches(query) {
                    ProcessTable(rows: members.filter { $0.matches(query) }, width: width - 28, zh: zh)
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
        let wrap = width < (store.taskDates != nil && width >= 600 ? 810 : 624)
        return VStack(alignment: .trailing, spacing: 8) {
            heading
            if wrap { historyFilters }
            HStack(spacing: 10) {
                if let page {
                    Text(zh ? "\(page.total) 条记录" : page.total == 1 ? "1 result" : "\(page.total) results")
                        .monospacedDigit().fixedSize()
                        .help(zh ? "从最后一次看到运行到首次发现结束。旧记录仅有发现时间。" :
                              "Last seen running to first observed end. Older records have only the observation time.")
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
            }
        }.padding(.bottom, 12).background(LFGN.paper)
    }

    // Keep the controls and the table on the same trailing edge, including with a visible scroll bar.
    private var history: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        if let err = store.historyError { Text(err).foregroundStyle(LFGN.danger).padding(.bottom, 10) }
                        if let page = store.workflowPage {
                            workflowTable(page.rows)
                        } else if store.loadingHistory { ProgressView().controlSize(.small) }
                    } header: {
                        historyToolbar.id("history-header")
                    }
                }.padding(.bottom, 20)
            }
            .onChange(of: store.workflowPage?.page) {
                proxy.scrollTo("history-header", anchor: .top)
            }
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
                            .padding(.horizontal, 16).frame(height: 34).background(LFGN.paper.opacity(0.7))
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
                        }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 40)
                        if row.id != rows.last?.id { Divider().padding(.horizontal, 16) }
                    }
                }
            }
        }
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
    @State private var detailsHeight: CGFloat?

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
                    HStack {
                        WorkflowName(wf: workflow, zh: zh)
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
                    }.fixedSize(horizontal: false, vertical: true)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            workflowDetails(workflow)
                            if let rows = store.currentTasks?.members[workflow.id], !rows.isEmpty {
                                ProcessTable(rows: rows, width: panelWidth - 36, zh: zh)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Measure wrapped rule text and live rows, not the scroll viewport.
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: {
                            detailsHeight = $0
                        }
                    }
                    .frame(maxHeight: detailsHeight)
                    .scrollBounceBehavior(.basedOnSize)
                }
                .padding(18)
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
        VStack(alignment: .leading, spacing: 7) {
            if let rules = wf.ruleText(failed: false, detail: true) {
                ruleRow(zh ? "运行中" : "Running", rules)
            }
            if let failed = wf.ruleText(failed: true, detail: true) ?? wf.errorSummary, !failed.isEmpty {
                ruleRow(zh ? "已报错" : "Failed", failed, warning: true)
            }
            if let cwd = wf.cwd, !cwd.isEmpty { pathRow(zh ? "工作目录" : "Directory", cwd) }
            if let log = wf.logFile, !log.isEmpty { pathRow(zh ? "日志" : "Log", log) }
            else { Text(zh ? "日志路径不可用" : "Log path unavailable") }
            HStack(spacing: 12) {
                Text("PID \(String(wf.pid))")
                if let count = wf.procCount { Text(zh ? "\(count) 个进程" : "\(count) processes") }
                if let age = wf.logAgeS { Text("\(zh ? "日志" : "Log") \(Fmt.ago(Double(age), zh: zh))") }
                if let at = wf.progressAt { Text("\(zh ? "步数变化" : "Step Δ") \(Fmt.stamp(at))") }
            }
        }.font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.label)
    }

    private func pathRow(_ label: String, _ path: String) -> some View {
        HStack(spacing: 8) {
            Text(label).fixedSize()
            Text(path).lineLimit(1).truncationMode(.middle).help(path).textSelection(.enabled)
            CopyCommand(command: path, zh: zh, label: (zh ? "复制" : "Copy ") + label)
        }
    }

    private func ruleRow(_ label: String, _ text: String, warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).fixedSize()
            Text(text).font(.system(size: 12, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.foregroundStyle(warning ? LFGN.warning : LFGN.secondary)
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
        let sorted = sort.sorted(rows, ascending: ascending)
        let ids = sorted.map(\.id)
        LazyVStack(spacing: 0) {
            HStack(spacing: 9) {
                if !compact { Text(zh ? "程序 / PID" : "Process / PID") }
                Spacer(minLength: 0)
                header(zh ? "CPU 核" : "CPU cores", .cores, 78)
                header("RSS", .rss, 75)
                header(zh ? "GPU / 显存" : "GPU / VRAM", .vram, 128)
                header(zh ? "已运行" : "Elapsed", .elapsed, 69)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(LFGN.paper.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
            .font(.system(size: 12)).foregroundStyle(LFGN.label)
            ForEach(inspection.rows(sorted)) { row in
                Divider()
                Button {
                    inspection.refresh([])
                    inspection.toggle(row.id, in: ids)
                } label: { process(row) }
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
                            ScrollView {
                                Text(row.args.flatMap { $0.isEmpty ? nil : $0 } ?? row.shortCmd)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
                                .modifier(InspectorFocus())
                        }.padding(14).frame(width: min(500, width - 24))
                    }
            }
        }
        .onChange(of: ids) { inspection.refresh(ids) }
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

    private func process(_ p: LiveProcess) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                             : AnyLayout(HStackLayout(spacing: 9))
        return layout {
            HStack(spacing: 9) {
                Text(p.shortCmd).lineLimit(1).truncationMode(.middle).fontWeight(.medium).help(p.shortCmd)
                Spacer(minLength: 0)
                Text("PID \(String(p.pid))").font(.system(size: 12)).foregroundStyle(LFGN.label).fixedSize()
            }
            HStack(spacing: 9) {
                if compact { Spacer(minLength: 0) }
                Text(Fmt.cores(p.cores)).frame(width: 78, alignment: .trailing)
                Text(Fmt.rss(p.rssGb)).frame(width: 75, alignment: .trailing)
                VStack(alignment: .trailing, spacing: 2) {
                    if p.devices.isEmpty { Text("—").foregroundStyle(LFGN.label) }
                    ForEach(p.cards, id: \.index) { card in
                        Text("GPU \(card.index) · \(Fmt.mib(card.mib))")
                    }
                }.frame(width: 128, alignment: .trailing)
                Text(Fmt.duration(p.etimes.map(Double.init), zh: zh, compact: true))
                    .frame(width: 69, alignment: .trailing)
            }.lineLimit(1).minimumScaleFactor(0.88)
        }
        .foregroundStyle(LFGN.ink).font(.system(size: 13).monospacedDigit())
        .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
    }
}
