import SwiftUI
import AppKit

struct WorkflowsView: View {
    @Bindable var store: MonitorStore
    let width: CGFloat

    @State private var inspection = RowInspection()
    @State private var visibleWorkflow: WorkflowInfo.ID?
    @State private var showingSearch = false
    @State private var liveQuery = ""
    @FocusState private var focused: Bool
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
            HStack(spacing: 12) {
                Text(zh ? "任务" : "Tasks")
                    .font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink)
                Spacer(minLength: 0)
                Button {
                    if showingSearch || !searchText.wrappedValue.isEmpty { focused = true }
                    showingSearch = true
                } label: {
                    Image(systemName: "magnifyingglass").frame(width: 22, height: 24)
                }
                .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                .help(zh ? "搜索任务 (⌘F)" : "Find tasks (⌘F)")
                .accessibilityLabel(zh ? "搜索任务" : "Find tasks")
                MonitorPicker(selection: $store.taskView, options: TaskView.allCases.map { ($0, $0.label(zh)) })
            }
            if showingSearch || !searchText.wrappedValue.isEmpty {
                HStack {
                    let hint = current ? (zh ? "工作流、规则、程序或 PID" : "Workflow, rule, process or PID")
                                       : (zh ? "搜索工作流…" : "Search workflows…")
                    TextField(hint, text: searchText)
                        .textFieldStyle(.roundedBorder).focused($focused)
                        .onAppear { DispatchQueue.main.async { focused = true } }
                        .onExitCommand { closeSearch() }
                    Button(zh ? "取消" : "Cancel", action: closeSearch).buttonStyle(.plain)
                }
            }
            if current {
                live.opacity(store.isStale ? 0.72 : 1)
            } else {
                history
            }
        }
        .onChange(of: store.taskView) { showingSearch = false; liveQuery = "" }
        .padding([.horizontal, .top], 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func closeSearch() {
        searchText.wrappedValue = ""
        showingSearch = false
        focused = false
    }

    @ViewBuilder private var live: some View {
        if let snap = store.snapshot {
            let tasks = store.currentTasks ?? CurrentTasks(workflows: snap.prioritizedWorkflows, rows: [])
            let ids = tasks.workflows.map(\.id)
            let matches = tasks.workflows(matching: query)
            let others = tasks.other.filter { $0.matches(query) }
            let memberHits = matches.filter { !$0.matches(query) }.map(\.id)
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
                        Text(zh ? "其他进程" : "Other processes")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.top, matches.isEmpty ? 0 : 8)
                        NativeCard(padding: 0) {
                            ProcessTable(rows: others, width: width, zh: zh, foldQuiet: query.isEmpty)
                        }
                    } else if matches.isEmpty {
                        Text(query.isEmpty ? (zh ? "暂无可见任务" : "No visible tasks")
                                           : (zh ? "没有匹配的任务" : "No matching tasks"))
                            .foregroundStyle(LFGN.label).padding(.vertical, 12)
                    }
                }
                .scrollTargetLayout()
                .padding(.bottom, 20)
            }
            .scrollPosition(id: $visibleWorkflow, anchor: .top)
            .onChange(of: ids, initial: true) { inspection.refresh(ids) }
            .onChange(of: memberHits, initial: true) {
                for id in memberHits where !inspection.expanded.contains(id) { inspection.toggle(id, in: ids) }
            }
            .onChange(of: store.workflowTarget, initial: true) {
                guard let id = store.workflowTarget else { return }
                closeSearch()
                reveal(id, in: snap.prioritizedWorkflows)
                store.finishReveal()
            }
        } else if store.isConnecting { ProgressView() }
    }

    private func reveal(_ id: String, in active: [WorkflowInfo]) {
        guard let workflow = active.first(where: { $0.id == id }) else { return }
        inspection.reveal(workflow, in: active.map(\.id))
        Task { @MainActor in
            await Task.yield()
            if inspection.expanded.contains(id) { visibleWorkflow = id }
        }
    }

    private func workflowCard(_ wf: WorkflowInfo, members: [LiveProcess], ids: [String]) -> some View {
        let expanded = inspection.expanded.contains(wf.id)
        let compact = width < 700
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                             : AnyLayout(HStackLayout(spacing: 22))
        return NativeCard(leftAccent: wf.hasWarning ? LFGN.warning : nil, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Button { inspection.toggle(wf.id, in: ids) } label: {
                    HStack(spacing: 10) {
                        DisclosureArrow(open: expanded)
                        layout {
                            workflowName(wf)
                            HStack(spacing: compact ? 18 : 24) {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 6) {
                                        Text(wf.steps(zh))
                                        Spacer(minLength: 0)
                                        if wf.hasProgress { Text(Fmt.pct(wf.effectiveProgressPct)) }
                                    }
                                    if wf.hasProgress {
                                        SegmentedResourceBar(segments: [
                                            BarSegment(fraction: wf.effectiveProgressPct / 100, color: LFGN.ink)
                                        ], height: 5)
                                    }
                                }.frame(maxWidth: compact ? .infinity : min(255, width * 0.28))
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text("\(Fmt.cpuUsage(wf.cores, zh: zh)) · \(Fmt.rss(wf.rssGb)) RSS")
                                    Text((zh ? "已运行 " : "Elapsed ") + Fmt.duration(wf.elapsedS, zh: zh))
                                        .foregroundStyle(LFGN.label)
                                }.fixedSize()
                            }.font(.system(size: 12).monospacedDigit())
                        }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(LFGN.ink)
                .accessibilityValue(expanded ? (zh ? "已展开" : "Expanded") : (zh ? "已收起" : "Collapsed"))
                if expanded {
                    Divider()
                    workflowDetails(wf)
                    if !members.isEmpty {
                        let shown = wf.matches(query) ? members : members.filter { $0.matches(query) }
                        ProcessTable(rows: shown, width: width - 28, zh: zh, foldQuiet: false)
                    }
                }
            }
        }
    }

    private func workflowName(_ wf: WorkflowInfo) -> some View {
        let rule = wf.ruleText(failed: wf.status == "error", detail: false)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(wf.name).font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).help(wf.name)
                if let slots = wf.gpuSlots, !slots.isEmpty {
                    Text("GPU " + slots.map(String.init).joined(separator: ", "))
                        .font(.system(size: 12)).foregroundStyle(LFGN.gpu(slots[0])).lineLimit(1)
                }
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

    // MARK: - Local workflow results

    @ViewBuilder private var history: some View {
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
                if let range = store.taskDates {
                    Label(Fmt.archiveDay(range.first) + " – " + Fmt.archiveDay(range.last), systemImage: "calendar")
                } else {
                    Image(systemName: "calendar").accessibilityLabel(zh ? "筛选日期" : "Filter dates")
                }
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
        filters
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
                let metrics = HStack(spacing: 12) {
                    Text(row.totalSteps.map { "\(row.finishedSteps.map(String.init) ?? "—") / \($0)" } ?? "—")
                        .frame(minWidth: 64, alignment: .leading)
                    if width < 866 { Spacer(minLength: 0) }
                    Text("\(zh ? "峰值" : "Peak") \(Fmt.cores(row.peakCores))c · \(Fmt.rss(row.peakRssGb))")
                        .frame(minWidth: 132, alignment: .trailing)
                }
                let ended = Text(row.endLabel(zh)).help(row.endLabel(zh))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) {
                        metrics
                        ended.fixedSize().frame(minWidth: 176, alignment: .trailing)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        metrics
                        ended
                    }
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

// The table for a workflow includes its parent. Only ungrouped rows fold by activity.
private struct ProcessTable: View {
    let rows: [LiveProcess]
    let width: CGFloat
    let zh: Bool
    let foldQuiet: Bool

    @State private var sort: ProcessSort = .cores
    @State private var ascending = false
    @State private var inspection = RowInspection()
    @State private var showQuiet = false

    private var compact: Bool { width < 620 }

    var body: some View {
        let sorted = sort.sorted(rows, ascending: ascending)
        let quiet = foldQuiet ? rows.filter { !$0.active && (showQuiet || !inspection.expanded.contains($0.id)) }.count : 0
        let displayed = inspection.rows(sorted).filter {
            !foldQuiet || showQuiet || $0.active || inspection.expanded.contains($0.id)
        }
        let ids = sorted.map(\.id)
        LazyVStack(spacing: 0) {
            if !displayed.isEmpty {
                HStack(spacing: 9) {
                    if !compact { Text(zh ? "程序 / PID" : "Process / PID").padding(.leading, 21) }
                    Spacer(minLength: 0)
                    header(zh ? "CPU 核" : "CPU cores", .cores, 78)
                    header("RSS", .rss, 75)
                    header(zh ? "GPU / 显存" : "GPU / VRAM", .vram, 128)
                    header(zh ? "已运行" : "Elapsed", .elapsed, 69)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(LFGN.paper.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                .font(.system(size: 12)).foregroundStyle(LFGN.label)
                ForEach(displayed) { row in
                    let expanded = inspection.expanded.contains(row.id)
                    VStack(alignment: .leading, spacing: 0) {
                        Divider()
                        Button { inspection.toggle(row.id, in: ids) } label: {
                            process(row, expanded: expanded)
                        }.buttonStyle(.plain)
                        if expanded {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(row.stat ?? "—").foregroundStyle(LFGN.label)
                                    .help(zh ? "进程状态" : "Process state")
                                if let args = row.args, !args.isEmpty {
                                    Text(args).font(.system(size: 12, design: .monospaced))
                                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    CopyCommand(command: args, zh: zh)
                                }
                            }.font(.system(size: 12)).padding(.horizontal, 13).padding(.bottom, 11)
                        }
                    }
                }
            }
            if quiet > 0 {
                if !displayed.isEmpty { Divider() }
                Button {
                    showQuiet.toggle()
                    if !showQuiet {
                        inspection.refresh(rows.filter(\.active).map(\.id))
                    }
                } label: {
                    HStack(spacing: 9) {
                        DisclosureArrow(open: showQuiet)
                        Text(zh ? "\(quiet) 个低占用进程" : "\(quiet) low-usage \(quiet == 1 ? "process" : "processes")")
                        Spacer()
                    }.font(.system(size: 12)).foregroundStyle(LFGN.label)
                        .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
                }.buttonStyle(.plain)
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

    private func process(_ p: LiveProcess, expanded: Bool) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                             : AnyLayout(HStackLayout(spacing: 9))
        return layout {
            HStack(spacing: 9) {
                DisclosureArrow(open: expanded)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.shortCmd).lineLimit(1).truncationMode(.middle).fontWeight(.medium).help(p.shortCmd)
                    Text("PID \(String(p.pid))").font(.system(size: 12)).foregroundStyle(LFGN.label)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 9) {
                if compact { Spacer(minLength: 0) }
                Text(Fmt.cores(p.cores)).frame(width: 78, alignment: .trailing)
                Text(Fmt.rss(p.rssGb)).frame(width: 75, alignment: .trailing)
                VStack(alignment: .trailing, spacing: 2) {
                    if p.devices.isEmpty { Text("—").foregroundStyle(LFGN.label) }
                    ForEach(p.cards, id: \.index) { card in
                        Text("GPU \(card.index) · \(Fmt.mib(card.mib))").foregroundStyle(LFGN.gpu(card.index))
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
