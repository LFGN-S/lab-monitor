import SwiftUI

struct UsersView: View {
    @Bindable var store: MonitorStore
    let width: CGFloat
    @State private var inspection = RowInspection()
    private var query: String { store.userQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func sortedUsers(_ users: [UserUsage]) -> [UserUsage] {
        let text = query
        let filtered = users.filter { $0.matches(text) }
        return filtered.sorted { a, b in
            let lhs = store.userAscending ? a : b
            let rhs = store.userAscending ? b : a
            switch store.userSort {
            case .active:
                if lhs.activeProcs != rhs.activeProcs { return lhs.activeProcs < rhs.activeProcs }
            case .cores:
                if lhs.cores != rhs.cores { return lhs.cores < rhs.cores }
                if lhs.rssGb != rhs.rssGb { return lhs.rssGb < rhs.rssGb }
            case .rss:
                if lhs.rssGb != rhs.rssGb { return lhs.rssGb < rhs.rssGb }
                if lhs.cores != rhs.cores { return lhs.cores < rhs.cores }
            case .gpu:
                if a.gpuMiB == nil || b.gpuMiB == nil {
                    if a.gpuMiB != b.gpuMiB { return a.gpuMiB != nil }
                    if (a.gpuSlots ?? []).isEmpty != (b.gpuSlots ?? []).isEmpty { return a.gpuSlots?.isEmpty == false }
                } else if let x = lhs.gpuMiB, let y = rhs.gpuMiB, x != y { return x < y }
            case .user:
                return lhs.user.localizedStandardCompare(rhs.user) == .orderedAscending
            }
            return a.user < b.user
        }
    }

    private var compact: Bool { width < 660 }
    private var wide: Bool { width >= 820 }
    private var metricWidth: CGFloat { compact ? 94 : 124 }
    private var columnGap: CGFloat { compact ? 6 : 12 }
    private let gpuWidth: CGFloat = 152
    private let activeWidth: CGFloat = 54
    private var userWidth: CGFloat? { wide ? 140 : nil }

    private func topProgram(_ user: UserUsage) -> some View {
        let text = user.programs?.first?.label ?? "—"
        return Text(text).font(.system(size: wide ? 13 : 12, design: .monospaced))
            .foregroundStyle(LFGN.secondary).lineLimit(1).truncationMode(.middle).help(text)
    }

    private func toggleSort(_ col: UserSortColumn) {
        if store.userSort == col {
            store.userAscending.toggle()
        } else {
            store.userSort = col
            store.userAscending = (col == .user)
        }
        inspection.reorder(sortedUsers(store.snapshot?.users ?? []).map(\.id))
    }

    var body: some View {
        let zh = store.zh
        StableScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StatusBanner(store: store)

                if let snap = store.snapshot {
                    let sorted = sortedUsers(snap.users ?? [])
                    let users = inspection.rows(sorted)
                    let ids = sorted.map(\.id)

                    HStack(spacing: columnGap) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(zh ? "用户占用" : "User Activity")
                                .font(.system(size: 23, weight: .regular, design: .serif))
                                .foregroundStyle(LFGN.ink)
                            Text("\(users.count) \(zh ? "位用户" : users.count == 1 ? "user" : "users")")
                                .font(.system(size: 12)).foregroundStyle(LFGN.label)
                        }

                        Spacer()

                        MonitorSearchField(zh ? "搜索用户或程序" : "User or program", text: $store.userQuery, zh: zh)
                    }

                    NativeCard(padding: 0) {
                        VStack(spacing: 0) {
                            headerRow(zh: zh)
                            Divider().overlay(LFGN.line)

                            if users.isEmpty {
                                Text(zh ? "无匹配用户" : "No matching users")
                                    .font(.system(size: 13))
                                    .foregroundStyle(LFGN.label)
                                    .padding(20)
                            } else {
                                ForEach(Array(users.enumerated()), id: \.element.id) { idx, user in
                                    let expanded = inspection.expanded.contains(user.id)
                                    Button { inspection.toggle(user.id, in: ids) } label: {
                                        userRow(user, snap: snap, zh: zh).contentShape(Rectangle())
                                    }.buttonStyle(InteractiveStyle())
                                        .disabled(user.programs?.isEmpty != false)
                                        .help(processHint(user, zh: zh))
                                        .accessibilityValue(expanded ? (zh ? "已展开" : "Expanded") : (zh ? "已收起" : "Collapsed"))
                                    if expanded { programs(user, snap: snap) }
                                    if idx < users.count - 1 {
                                        Divider().padding(.horizontal, 16)
                                    }
                                }
                            }
                        }
                    }

                    .onChange(of: ids) { inspection.refresh(ids) }
                    .opacity(store.isStale ? 0.72 : 1)
                } else if store.isConnecting {
                    ContentUnavailableView(
                        zh ? "等待数据" : "Waiting for Telemetry",
                        systemImage: "person.2"
                    )
                    .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
            .frame(maxWidth: 1040)
            .padding(.vertical, 20)
        }
    }

    private func headerRow(zh: Bool) -> some View {
        HStack(spacing: columnGap) {
            sortHeader(zh ? "用户" : "User", col: .user, alignment: .leading)
                .padding(.leading, 18)
                .frame(width: userWidth, alignment: .leading)
                .frame(maxWidth: wide ? nil : .infinity, alignment: .leading)
            if wide {
                Text(zh ? "主要程序" : "Top program")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(zh ? "优先显示占用显卡的程序，其次按 CPU、内存排序。" :
                          "Active executables ranked by GPU use, then CPU and RSS.")
            }
            sortHeader(zh ? "活跃" : "Active", col: .active, alignment: .trailing)
                .frame(width: activeWidth, alignment: .trailing)
            sortHeader(zh ? "CPU（核）" : "CPU (cores)", col: .cores, alignment: .trailing)
                .frame(width: metricWidth, alignment: .trailing)
            sortHeader("RSS (GiB)", col: .rss, alignment: .trailing)
                .frame(width: metricWidth, alignment: .trailing)
                .help(zh ? "RSS 可能重复统计共享页。" : "Shared pages can appear in more than one process’s RSS.")
            if !compact {
                sortHeader(zh ? "显卡 / 显存" : "GPU / VRAM", col: .gpu, alignment: .trailing)
                    .frame(width: gpuWidth, alignment: .trailing)
                    .help(zh ? "仅统计可归属的计算进程显存。" : "VRAM attributed to visible compute processes.")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
        .font(.system(size: 12, weight: .medium)).foregroundStyle(LFGN.label)
        .background(LFGN.paper.opacity(0.7))
    }

    private func sortHeader(_ title: String, col: UserSortColumn, alignment: Alignment) -> some View {
        Button {
            toggleSort(col)
        } label: {
            HStack(spacing: 4) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                    .font(.system(size: 12).weight(store.userSort == col ? .semibold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.9)
                    .foregroundStyle(store.userSort == col ? LFGN.ink : LFGN.label)
                if store.userSort == col {
                    Image(systemName: store.userAscending ? "arrow.up" : "arrow.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(LFGN.series)
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
        }
        .buttonStyle(InteractiveStyle())
    }

    private func processHint(_ user: UserUsage, zh: Bool) -> String {
        let count = "\(user.activeProcs) / \(user.totalProcs.map(String.init) ?? "—")"
        return zh ? "活跃 / 可见进程 \(count) · 总计含低占用进程" :
                    "Active / visible processes \(count) · Totals include low-usage processes"
    }

    private func userRow(_ u: UserUsage, snap: Snapshot, zh: Bool) -> some View {
        return HStack(spacing: columnGap) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    DisclosureArrow(open: inspection.expanded.contains(u.id)).opacity(u.programs?.isEmpty == false ? 1 : 0)
                    Text(u.user)
                        .font(.system(size: 13))
                        .foregroundStyle(LFGN.ink)
                        .lineLimit(1).truncationMode(.middle).help(u.user)
                    if u.isMe {
                        QuietBadge(text: zh ? "我" : "Me", color: LFGN.series, tinted: true).fixedSize()
                    }
                }
                if !wide { topProgram(u).padding(.leading, 18) }
                if compact, !(u.gpuSlots ?? []).isEmpty { gpuUsage(u.gpuSlots, u.gpuMiB).padding(.leading, 18) }
            }
            .frame(width: userWidth, alignment: .leading)
            .frame(maxWidth: wide ? nil : .infinity, alignment: .leading)
            if wide { topProgram(u).frame(maxWidth: .infinity, alignment: .leading) }
            usageCells(u.activeProcs, u.cores, u.rssGb, u.gpuSlots, u.gpuMiB, snap: snap)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, wide ? 0 : 6)
        .frame(minHeight: wide ? 42 : 52)
        .background(u.isMe ? LFGN.gold.opacity(0.065) : Color.clear)
    }

    private func programs(_ user: UserUsage, snap: Snapshot) -> some View {
        VStack(spacing: 0) {
            ForEach(user.programs ?? []) { program in
                HStack(spacing: columnGap) {
                    if wide { Color.clear.frame(width: userWidth, height: 1) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(program.name).font(.system(size: 12, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle).help(program.name)
                        if compact && !program.gpuSlots.isEmpty { gpuUsage(program.gpuSlots, program.gpuMiB) }
                    }
                    .padding(.leading, wide ? 0 : 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    usageCells(program.count, program.cores, program.rssGb, program.gpuSlots, program.gpuMiB,
                               snap: snap, detail: true)
                }
                .padding(.horizontal, 16).padding(.vertical, 7)
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.secondary)
            }
        }
        .padding(.vertical, 3)
        .background(LFGN.surfaceSub)
    }

    private func gpuUsage(_ slots: [Int]?, _ mib: Double?) -> some View {
        let text = Fmt.gpu(slots ?? [], mib: mib)
        return Text(text).monospacedDigit().foregroundStyle(LFGN.secondary)
            .lineLimit(compact ? 2 : 1).minimumScaleFactor(0.85).help(text)
    }

    @ViewBuilder private func usageCells(_ active: Int, _ cores: Double, _ rss: Double, _ slots: [Int]?,
                                         _ mib: Double?, snap: Snapshot, detail: Bool = false) -> some View {
        Text(String(active)).monospacedDigit().frame(width: activeWidth, alignment: .trailing)
        metricCell(amount: formatMetricAmount(cores),
                   share: snap.cpu.totalCores > 0 ? cores / Double(snap.cpu.totalCores) : 0, detail: detail)
            .frame(width: metricWidth, alignment: .trailing)
        metricCell(amount: formatMetricAmount(rss),
                   share: snap.memory.totalGb > 0 ? rss / snap.memory.totalGb : 0, detail: detail)
            .frame(width: metricWidth, alignment: .trailing)
        if !compact { gpuUsage(slots, mib).frame(width: gpuWidth, alignment: .trailing) }
    }

    private func metricCell(amount: String, share: Double, detail: Bool) -> some View {
        let pct = share * 100
        let layout = compact ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 3)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Text(amount).font(.system(size: detail ? 12 : 13, weight: detail ? .regular : .medium).monospacedDigit())
                .foregroundStyle(detail ? LFGN.secondary : LFGN.ink)
            Text(pct > 0 && pct < 0.1 ? "<0.1%" : Fmt.pct(pct))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.muted)
                .frame(width: 50, alignment: .trailing)
        }.lineLimit(1).minimumScaleFactor(0.9)
    }

    private func formatMetricAmount(_ val: Double) -> String {
        if val > 0 && val < 0.01 { return "<0.01" }
        if val > 0 && val < 0.1 {
            return String(format: "%.2f", val)
        }
        return String(format: "%.1f", val)
    }
}
