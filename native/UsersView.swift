import SwiftUI

struct UsersView: View {
    @Bindable var store: MonitorStore
    let width: CGFloat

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
            case .active:
                if lhs.activeProcs != rhs.activeProcs { return lhs.activeProcs < rhs.activeProcs }
                if lhs.cores != rhs.cores { return lhs.cores < rhs.cores }
            case .gpu:
                if lhs.gpuMiB != rhs.gpuMiB { return (lhs.gpuMiB ?? -1) < (rhs.gpuMiB ?? -1) }
            case .user:
                return lhs.user.localizedStandardCompare(rhs.user) == .orderedAscending
            }
            return a.user < b.user
        }
    }

    private var compact: Bool { width < 710 }
    private var metricWidth: CGFloat { compact ? 92 : 132 }
    private var columnGap: CGFloat { compact ? 6 : 14 }

    private func toggleSort(_ col: UserSortColumn) {
        if store.userSort == col {
            store.userAscending.toggle()
        } else {
            store.userSort = col
            store.userAscending = (col == .user)
        }
    }

    var body: some View {
        let zh = store.zh
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StatusBanner(store: store)

                if let snap = store.snapshot {
                    let users = sortedUsers(snap.users ?? [])

                    HStack(spacing: columnGap) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(zh ? "多用户占用分布" : "User Activity")
                                .font(.system(size: 23, weight: .regular, design: .serif))
                                .foregroundStyle(LFGN.ink)
                            Text("\(users.count) \(zh ? "位用户" : users.count == 1 ? "user" : "users")")
                                .font(.system(size: 12)).foregroundStyle(LFGN.label)
                        }

                        Spacer()

                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(LFGN.label)
                                .font(.system(size: 12))
                            TextField(zh ? "筛选用户…" : "Filter user…", text: $store.userQuery)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .frame(width: min(190, width * 0.32))
                            if !store.userQuery.isEmpty {
                                Button {
                                    store.userQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(LFGN.controlLine)
                                        .font(.system(size: 12))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(LFGN.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(LFGN.line, lineWidth: 0.75)
                        )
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
                                    Button { store.openProcesses(owner: user.isMe ? .mine : .user(user.user)) } label: {
                                        userRow(user, snap: snap, zh: zh).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(zh ? "查看该用户的进程" : "Show this user's processes")
                                    if idx < users.count - 1 {
                                        Divider().padding(.horizontal, 16)
                                    }
                                }
                            }
                        }
                    }

                    .opacity(store.isStale ? 0.72 : 1)
                    Text(zh ? "进程列显示活跃数 / 可见总数。占比按整机容量计算，RSS 可能重复统计共享页。显存只统计可归属的计算进程。" :
                         "Processes show active / visible counts. Shares use host capacity. RSS may count shared pages twice. VRAM includes attributable compute processes only.")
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
                .frame(minWidth: 72, maxWidth: compact ? .infinity : 120, alignment: .leading)

            if !compact {
                sortHeader(zh ? "显卡 / 显存" : "GPU / VRAM", col: .gpu, alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            sortHeader(zh ? "进程" : "Processes", col: .active, alignment: .trailing)
                .frame(width: 72, alignment: .trailing)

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
            .frame(minWidth: 72, maxWidth: compact ? .infinity : 120, alignment: .leading)
            if !compact { gpuUsage(u).frame(maxWidth: .infinity, alignment: .trailing) }

            Text("\(u.activeProcs) / \(u.totalProcs.map(String.init) ?? "—")")
                .help(zh ? "活跃 / 可见总数" : "Active / visible processes")
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(LFGN.secondary)
                .frame(width: 72, alignment: .trailing)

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
