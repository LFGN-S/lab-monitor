import SwiftUI

struct StorageView: View {
    let store: MonitorStore
    let width: CGFloat

    var body: some View {
        let zh = store.zh
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StatusBanner(store: store)

                if let disk = store.snapshot?.disk {
                    if disk.available == false {
                        NativeCard { Text(zh ? "磁盘读数不可用" : "Storage reading unavailable").foregroundStyle(LFGN.danger) }
                    } else { volumeOverviewCard(disk, zh: zh) }
                }

                personalDirectorySection(zh: zh)
            }
            .padding(20)
        }
    }

    private func volumeOverviewCard(_ disk: DiskMetrics, zh: Bool) -> some View {
        let isAlert = disk.alert
        let barColor: Color = isAlert ? LFGN.danger : LFGN.controlLine

        return NativeCard(accentBorder: isAlert ? LFGN.danger.opacity(0.6) : nil) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(zh ? "存储" : "Storage") (\(disk.mount))")
                        .font(.system(size: 18, weight: .regular, design: .serif))
                        .foregroundStyle(isAlert ? LFGN.danger : LFGN.ink)
                    Spacer()
                    if isAlert {
                        let limit = Fmt.cores(disk.threshold ?? 500)
                        StatusIndicator(text: zh ? "剩余空间紧张 (<\(limit) GiB)" : "Low free space (<\(limit) GiB)", color: LFGN.danger, prominent: true)
                    } else {
                        Text(String(format: "%.2f%% %@", disk.usedPct, zh ? "已用" : "used"))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(LFGN.secondary)
                    }
                }

                SegmentedResourceBar(
                    segments: [BarSegment(fraction: min(1, disk.usedPct / 100.0), color: barColor)],
                    height: 8
                )

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: width < 540 ? 3 : 5), spacing: 12) {
                    MicroStat(label: zh ? "剩余" : "Free", value: Fmt.gib(disk.freeGb), valueColor: isAlert ? LFGN.danger : LFGN.ink)
                    MicroStat(label: zh ? "已用" : "Used", value: Fmt.gib(disk.usedGb))
                    MicroStat(label: zh ? "总容量" : "Total", value: Fmt.gib(disk.totalGb))
                    MicroStat(label: zh ? "1 小时变化" : "1h change", value: Fmt.deltaGib(disk.changes?["1"] ?? nil), alignment: .trailing)
                    MicroStat(label: zh ? "24 小时变化" : "24h change", value: Fmt.deltaGib(disk.changes?["24"] ?? nil), alignment: .trailing)
                }
            }
        }
    }

    private func personalDirectorySection(zh: Bool) -> some View {
        let scan = store.state?.diskScan
        let isScanning = store.isScanningDisk || store.state?.diskScanning == true
        let totalEntry = scan?.entries.first(where: { $0.name == "~ (total)" })
        let items = (scan?.entries ?? [])
            .filter { $0.name != "~ (total)" }
            .sorted { $0.gb > $1.gb }
        let homePath = scan?.path ?? store.state?.home ?? "~"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(zh ? "个人存储" : "Personal Storage")
                            .font(.system(size: 18, weight: .regular, design: .serif))
                            .foregroundStyle(LFGN.ink)
                        if let total = totalEntry {
                            QuietBadge(text: Fmt.gib(total.gb), color: LFGN.ink)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(homePath)
                            .font(.system(size: 12).monospacedDigit())
                        if let scan {
                            let label = store.state?.diskError != nil
                                ? (zh ? "上次成功扫描" : "Last successful scan")
                                : (zh ? "更新于" : "Updated")
                            Text("· \(label) \(Fmt.stamp(scan.scannedAt))")
                                .font(.system(size: 12).monospacedDigit())
                        }
                    }
                    .foregroundStyle(LFGN.label)
                }

                Spacer()

                Button {
                    Task { await store.triggerDiskScan() }
                } label: {
                    HStack(spacing: 6) {
                        if isScanning {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(isScanning ? (zh ? "扫描中…" : "Scanning…") : (zh ? "立即扫描" : "Scan now"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(isScanning || store.state?.ok != true)
            }

            if let err = store.state?.diskError, !isScanning {
                Text("\(zh ? "扫描失败" : "Scan failed") · \(err)")
                    .font(.system(size: 12))
                    .foregroundStyle(LFGN.danger)
            }

            NativeCard(padding: 0) {
                if items.isEmpty {
                    Text(isScanning
                         ? (zh ? "正在后台扫描个人目录…" : "Scanning personal directories…")
                         : (zh ? "暂无目录扫描结果" : "No directory scan results yet"))
                        .font(.system(size: 13))
                        .foregroundStyle(LFGN.label)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        if width >= 860 && items.count >= 8 {
                            let middle = (items.count + 1) / 2
                            directoryTable(items[..<middle], total: totalEntry?.gb)
                            Divider()
                            directoryTable(items[middle...], total: totalEntry?.gb)
                        } else {
                            directoryTable(items[...], total: totalEntry?.gb)
                        }
                    }
                }
            }
        }
    }

    private func directoryTable(_ entries: ArraySlice<DiskScanEntry>, total: Double?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text(store.zh ? "目录" : "Directory").padding(.leading, 24)
                Spacer()
                Text(store.zh ? "大小" : "Size").frame(width: 78, alignment: .trailing)
                Text(store.zh ? "占比" : "Share").frame(width: 56, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(LFGN.label)
            .padding(.horizontal, 16).frame(height: 34)
            .background(LFGN.paper.opacity(0.7))
            Divider()
            ForEach(entries) { entry in
                if entry.id != entries.first?.id { Divider().padding(.horizontal, 16) }
                directoryRow(entry, totalGb: total)
            }
        }.frame(maxWidth: .infinity)
    }

    private func directoryRow(_ entry: DiskScanEntry, totalGb: Double?) -> some View {
        let sharePct: String? = {
            guard let totalGb, totalGb > 0 else { return nil }
            let p = (entry.gb / totalGb) * 100.0
            return p > 0 && p < 0.1 ? "<0.1%" : Fmt.pct(p)
        }()

        return HStack(spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 13)).foregroundStyle(LFGN.muted).frame(width: 16)
                Text(entry.name).font(.system(size: 13))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(entry.name)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.gb > 0 && entry.gb < 1.0 / 1024 ? "<1 MiB" : Fmt.mib(entry.gb * 1024))
                .font(.system(size: 13).monospacedDigit()).frame(width: 78, alignment: .trailing)
            Text(sharePct ?? "—").font(.system(size: 12).monospacedDigit())
                .foregroundStyle(LFGN.label).frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 40)
    }
}
