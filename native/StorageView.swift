import SwiftUI

struct StorageView: View {
    let store: MonitorStore
    let width: CGFloat

    private var zh: Bool { store.zh }
    private var sideBySide: Bool { width >= 900 }
    private var scanning: Bool { store.isScanningDisk || store.state?.diskScanning == true }

    var body: some View {
        let layout = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                                : AnyLayout(VStackLayout(alignment: .leading, spacing: 22))
        let entries = store.state?.diskScan?.entries ?? []
        let total = store.state?.diskScan?.partial == true ? nil : entries.first(where: { $0.name == "~ (total)" })?.gb
        let items = entries.filter { $0.name != "~ (total)" }
            .sorted { $0.gb == $1.gb ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.gb > $1.gb }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StatusBanner(store: store)
                if store.snapshot != nil || store.state?.diskScan != nil || store.plot != nil {
                    layout {
                        sharedStorage(rowCount: items.count)
                            .frame(width: sideBySide ? min(400, width * 0.355) : nil)
                        personalStorage(items, total: total)
                    }.opacity(store.isStale ? 0.72 : 1)
                } else if store.isConnecting {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 160)
                }
            }
            .frame(maxWidth: 1160)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
    }

    private func heading(_ title: String, path: String, time: String?, total: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 23, design: .serif)).foregroundStyle(LFGN.ink)
                    .lineLimit(1).minimumScaleFactor(0.85)
                if let total { QuietBadge(text: Fmt.gib(total), color: LFGN.ink) }
            }
            HStack(spacing: 8) {
                Text(path).lineLimit(1).truncationMode(.middle).help(path)
                if let time { Text("·  " + time).fixedSize() }
            }.font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.label)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sharedStorage(rowCount: Int) -> some View {
        let disk = store.snapshot?.disk
        let time = store.snapshot.map { (zh ? "采样于 " : "Sampled at ") + Fmt.stamp($0.timestamp) }
        let horizontal = !sideBySide && width >= 625
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 20))
                                : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
        let height = sideBySide ? max(394, 37 + CGFloat(rowCount) * 35) : 0
        return VStack(alignment: .leading, spacing: 16) {
            heading(zh ? "共享存储" : "Shared storage", path: disk?.mount ?? store.profile?.mount ?? "—", time: time)
            NativeCard(padding: 20) {
                layout {
                    if let disk, disk.available != false {
                        VStack(alignment: .leading, spacing: 12) {
                            volume(disk)
                            if sideBySide { Spacer(minLength: 4) }
                            HStack {
                                Text(zh ? "已用 / 总容量" : "Used / Total").foregroundStyle(LFGN.label)
                                Spacer(minLength: 2)
                                Text("\(Fmt.gib(disk.usedGb)) / \(Fmt.gib(disk.totalGb))").fontWeight(.medium)
                            }.font(.system(size: 13).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.88)
                            if horizontal { Divider(); changes(disk) }
                        }
                        .frame(width: horizontal ? 265 : nil)
                    } else if let disk {
                        Label(disk.unavailable(zh), systemImage: "internaldrive").foregroundStyle(LFGN.danger)
                    }
                    if disk != nil { Divider() }
                    VStack(spacing: 8) {
                        HStack {
                            Text(zh ? "剩余空间" : "Free space").font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Text(zh ? "过去 24 小时" : "Last 24 hours")
                                .font(.system(size: 12)).foregroundStyle(LFGN.label)
                        }
                        trend.frame(height: sideBySide ? 175 : 127)
                        if let error = store.historyError {
                            Text(error).font(.system(size: 12)).foregroundStyle(LFGN.danger).lineLimit(2).help(error)
                        }
                    }
                    if !horizontal, let disk, disk.available != false {
                        if sideBySide { Spacer(minLength: 2) }
                        changes(disk)
                    }
                }
                .frame(minHeight: max(0, height - 40), alignment: .topLeading)
                .foregroundStyle(LFGN.ink)
            }
        }
    }

    private func volume(_ disk: DiskMetrics) -> some View {
        let free = Fmt.gib(disk.freeGb).split(separator: " ")
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(free.first ?? "—")).font(.system(size: sideBySide ? 45 : 36, weight: .semibold).monospacedDigit())
                Text(String(free.last ?? "") + (zh ? " 可用" : " free"))
                    .font(.system(size: 18, weight: .medium)).foregroundStyle(LFGN.secondary)
            }.lineLimit(1).minimumScaleFactor(0.8)
            if disk.alert {
                let difference = store.diskThreshold.map { delta -> String in
                    let value = delta - disk.freeGb
                    return value < 0.1 ? "<0.1 GiB" : Fmt.gib(value)
                }
                let message = difference.map { zh ? "低于告警阈值 \($0)" : "\($0) below the alert threshold" }
                Label(message ?? (zh ? "剩余空间紧张" : "Low free space"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(LFGN.danger)
            }
        }
    }

    @ViewBuilder private var trend: some View {
        if let plot = store.plot, plot.stats["disk_free_gb"]?.isEmpty == false {
            StorageTrend(data: plot, threshold: store.diskThreshold, zh: zh)
        } else if store.loadingHistory {
            ProgressView().controlSize(.small)
        } else {
            Text(zh ? "暂无读数" : "No readings").foregroundStyle(LFGN.label)
        }
    }

    private func changes(_ disk: DiskMetrics) -> some View {
        HStack(spacing: 16) {
            DiskChange(disk: disk, hours: 1, zh: zh, alignment: .leading, emphasized: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider().frame(height: 38)
            DiskChange(disk: disk, hours: 24, zh: zh, alignment: .leading, emphasized: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func personalStorage(_ items: [DiskScanEntry], total: Double?) -> some View {
        let scan = store.state?.diskScan
        let stamp = scan.map { (zh ? "上次扫描 " : "Last scan at ") + Fmt.stamp($0.scannedAt) }
        let title = heading(zh ? "个人存储" : "Personal storage", path: scan?.path ?? store.state?.home ?? "~",
                            time: stamp, total: total)
        return VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { title; scanButton }
                VStack(alignment: .leading, spacing: 10) { title; scanButton }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let err = store.state?.diskError, !scanning {
                Text("\(zh ? "扫描失败" : "Scan failed") · \(err)")
                    .font(.system(size: 13)).foregroundStyle(LFGN.danger)
            }
            if scan?.partial == true {
                let last = scan?.lastComplete.map { (zh ? " 上次完整扫描 " : " Last complete scan ") + Fmt.stamp($0) } ?? ""
                Text((zh ? "扫描不完整，目录大小可能偏低。总量与占比暂不可用。" :
                      "Partial scan. Sizes may be understated. Totals and shares are unavailable.") + last)
                    .font(.system(size: 13)).foregroundStyle(LFGN.warning)
            }
            NativeCard(padding: 0) {
                if items.isEmpty {
                    Text(scanning
                         ? (zh ? "正在后台扫描个人目录…" : "Scanning personal directories…")
                         : (zh ? "暂无目录扫描结果" : "No directory scan results yet"))
                        .font(.system(size: 13)).foregroundStyle(LFGN.label)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    directoryTable(items, total: total)
                }
            }
        }
    }

    private var scanButton: some View {
        Button {
            Task { await store.triggerDiskScan() }
        } label: {
            HStack(spacing: 6) {
                Group {
                    if scanning { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }.frame(width: 16, height: 16)
                ZStack {
                    Text(zh ? "扫描中…" : "Scanning…").hidden()
                    Text(scanning ? (zh ? "扫描中…" : "Scanning…") : (zh ? "立即扫描" : "Scan now"))
                }
            }.font(.system(size: 13)).fixedSize()
        }
        .buttonStyle(.bordered).controlSize(.regular)
        .disabled(scanning || store.state?.ok != true || store.isStale)
    }

    private var shareWidth: CGFloat { zh || width < 490 ? 72 : 116 }

    private func directoryTable(_ entries: [DiskScanEntry], total: Double?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(zh ? "主要目录" : "Top directories").padding(.leading, 28)
                Spacer(minLength: 0)
                Text(zh ? "大小" : "Size").frame(width: 82, alignment: .trailing)
                Text(zh ? "占个人用量" : (width < 490 ? "Share" : "Of personal total"))
                    .frame(width: shareWidth, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(LFGN.label)
            .padding(.horizontal, 16).frame(height: 36)
            .background(LFGN.paper.opacity(0.7))
            Divider()
            ForEach(entries) { entry in
                directoryRow(entry, total: total)
                    .overlay(alignment: .bottom) {
                        if entry.id != entries.last?.id { Divider().padding(.horizontal, 16) }
                    }
            }
        }.frame(maxWidth: .infinity)
    }

    private func directoryRow(_ entry: DiskScanEntry, total: Double?) -> some View {
        let percent = total.flatMap { $0 > 0 ? entry.gb / $0 * 100 : nil }
        let leading = (percent ?? 0) > 50
        let share = percent.map { $0 < 0.1 ? "<0.1%" : Fmt.pct($0) } ?? "—"
        // Older scans rounded to hundredths of a GiB before caching.
        let size = entry.gb == 0 ? "<0.01 GiB" : (entry.gb < 1.0/1024 ? "<1 MiB" : Fmt.mib(entry.gb * 1024))
        return HStack(spacing: 12) {
            Image(systemName: leading ? "folder.fill" : "folder")
                .foregroundStyle(leading ? LFGN.series : LFGN.controlLine).frame(width: 16)
            Text(entry.name).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                .help(entry.name).frame(maxWidth: .infinity, alignment: .leading)
            Text(size).monospacedDigit().frame(width: 82, alignment: .trailing)
            Text(share).monospacedDigit().foregroundStyle(leading ? LFGN.series : LFGN.secondary)
                .frame(width: shareWidth, alignment: .trailing)
        }
        .font(.system(size: 13, weight: leading ? .semibold : .regular))
        .foregroundStyle(LFGN.ink).padding(.horizontal, 16).frame(height: 35)
        .background(leading ? LFGN.gold.opacity(0.09) : Color.clear)
    }
}
