import SwiftUI

struct UsersView: View {
    @Bindable var store: MonitorStore
    let width: CGFloat
    @State private var inspection = RowInspection()
    @State private var searching = false
    @FocusState private var focused: Bool

    private func sortedUsers(_ users: [UserUsage]) -> [UserUsage] {
        let filtered = store.userQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? users
            : users.filter {
                $0.user.localizedCaseInsensitiveContains(store.userQuery)
            }
        return filtered.sorted { a, b in
            let lhs = store.userAscending ? a : b
            let rhs = store.userAscending ? b : a
            switch store.userSort {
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

    private var compact: Bool { width < 620 }
    private var metricWidth: CGFloat { compact ? 92 : 132 }
    private var columnGap: CGFloat { compact ? 6 : 14 }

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
        ScrollView {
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

                        if searching || !store.userQuery.isEmpty {
                            TextField(zh ? "搜索用户…" : "Find a user…", text: $store.userQuery)
                                .textFieldStyle(.roundedBorder).frame(width: min(190, width * 0.36))
                                .focused($focused)
                                .onAppear { DispatchQueue.main.async { focused = true } }
                                .onExitCommand { store.userQuery = ""; searching = false }
                            Button(zh ? "取消" : "Cancel") { store.userQuery = ""; searching = false }
                                .buttonStyle(.plain)
                        } else {
                            Button { searching = true } label: {
                                Image(systemName: "magnifyingglass").frame(width: 22, height: 24)
                            }.buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                                .accessibilityLabel(zh ? "搜索用户" : "Find user")
                                .help(zh ? "搜索用户 (⌘F)" : "Find user (⌘F)")
                        }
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
                                    }.buttonStyle(.plain)
                                        .accessibilityValue(expanded ? (zh ? "已展开" : "Expanded") : (zh ? "已收起" : "Collapsed"))
                                    if expanded { programs(user, zh: zh) }
                                    if idx < users.count - 1 {
                                        Divider().padding(.horizontal, 16)
                                    }
                                }
                            }
                        }
                    }

                    .onChange(of: ids) { inspection.refresh(ids) }
                    .opacity(store.isStale ? 0.72 : 1)
                    Text(zh ? "展开查看活跃程序汇总。RSS 可能重复统计共享页，显存仅统计可归属的计算进程。" :
                         "Expand a user to see active programs. RSS can include shared pages more than once. VRAM covers attributable compute processes only.")
                        .font(.system(size: 12)).foregroundStyle(LFGN.label)
                } else if store.isConnecting {
                    ContentUnavailableView(
                        zh ? "等待数据" : "Waiting for Telemetry",
                        systemImage: "person.2"
                    )
                    .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
            .frame(maxWidth: 1040)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
    }

    private func headerRow(zh: Bool) -> some View {
        HStack(spacing: columnGap) {
            sortHeader(zh ? "用户" : "User", col: .user, alignment: .leading)
                .padding(.leading, 20)
                .frame(minWidth: 72, maxWidth: compact ? .infinity : 160, alignment: .leading)

            if !compact {
                sortHeader(zh ? "显卡 / 显存" : "GPU / VRAM", col: .gpu, alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            sortHeader(zh ? "CPU（核）" : "CPU (cores)", col: .cores, alignment: .trailing)
                .frame(width: metricWidth, alignment: .trailing)

            sortHeader("RSS (GiB)", col: .rss, alignment: .trailing)
                .frame(width: metricWidth, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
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
                    .foregroundStyle(store.userSort == col ? LFGN.ink : LFGN.label)
                if store.userSort == col {
                    Image(systemName: store.userAscending ? "arrow.up" : "arrow.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(LFGN.series)
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
        }
        .buttonStyle(.plain)
    }

    private func userRow(_ u: UserUsage, snap: Snapshot, zh: Bool) -> some View {
        let cpuShare = snap.cpu.totalCores > 0 ? (u.cores / Double(snap.cpu.totalCores)) : 0
        let memShare = snap.memory.totalGb > 0 ? (u.rssGb / snap.memory.totalGb) : 0

        return HStack(spacing: columnGap) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    DisclosureArrow(open: inspection.expanded.contains(u.id))
                    Text(u.user)
                        .font(.system(size: 13))
                        .foregroundStyle(LFGN.ink)
                        .lineLimit(1).truncationMode(.middle).help(u.user)
                    if u.isMe {
                        QuietBadge(text: zh ? "我" : "Me", color: LFGN.series, tinted: true).fixedSize()
                    }
                }
                if compact, !(u.gpuSlots ?? []).isEmpty { gpuUsage(u) }
            }
            .frame(minWidth: 72, maxWidth: compact ? .infinity : 160, alignment: .leading)
            if !compact { gpuUsage(u).frame(maxWidth: .infinity, alignment: .trailing) }

            metricCell(
                amount: formatMetricAmount(u.cores),
                share: cpuShare
            )
            .frame(width: metricWidth, alignment: .trailing)

            metricCell(
                amount: formatMetricAmount(u.rssGb),
                share: memShare
            )
            .frame(width: metricWidth, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: compact ? 52 : 40)
        .background(u.isMe ? LFGN.gold.opacity(0.065) : Color.clear)
    }

    private func programs(_ user: UserUsage, zh: Bool) -> some View {
        let count = "\(user.activeProcs) / \(user.totalProcs.map(String.init) ?? "—")"
        return VStack(alignment: .leading, spacing: 9) {
            Text(zh ? "活跃进程 / 可见进程　\(count)" : "Active / visible processes   \(count)")
                .foregroundStyle(LFGN.label)
            ForEach(user.programs ?? []) { program in
                let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                     : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    Text(program.name + (program.count > 1 ? " × \(program.count)" : ""))
                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(program.name)
                    if !compact { Spacer(minLength: 0) }
                    HStack(spacing: 12) {
                        if !program.gpuSlots.isEmpty {
                            Text("GPU " + program.gpuSlots.map(String.init).joined(separator: ", ") +
                                 " · " + Fmt.mib(program.gpuMiB))
                        }
                        Text(Fmt.cpuUsage(program.cores, zh: zh))
                            .frame(width: compact ? nil : metricWidth, alignment: .trailing)
                        Text("\(Fmt.rss(program.rssGb)) RSS")
                            .frame(width: compact ? nil : metricWidth, alignment: .trailing)
                    }.foregroundStyle(LFGN.secondary)
                }
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 36).padding(.trailing, 16).padding(.vertical, 10)
        .background(LFGN.surfaceSub)
    }

    private func gpuUsage(_ user: UserUsage) -> some View {
        let names = (user.gpuSlots ?? []).map { String($0) }.joined(separator: ", ")
        let text = names.isEmpty ? "—" : "GPU \(names) · " + Fmt.mib(user.gpuMiB)
        return Text(text).font(.system(size: compact ? 12 : 13).monospacedDigit())
            .foregroundStyle(LFGN.secondary).lineLimit(compact ? 2 : 1).help(text)
    }

    private func metricCell(amount: String, share: Double) -> some View {
        let pct = share * 100
        let layout = compact ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 3)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Text(amount).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(LFGN.ink)
            Text(pct > 0 && pct < 0.1 ? "<0.1%" : Fmt.pct(pct))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(LFGN.muted)
                .frame(width: 50, alignment: .trailing)
        }.lineLimit(1).minimumScaleFactor(0.9)
    }

    private func formatMetricAmount(_ val: Double) -> String {
        if val > 0 && val < 0.1 {
            return String(format: "%.2f", val)
        }
        return String(format: "%.1f", val)
    }
}
