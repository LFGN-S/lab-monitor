import AppKit
import SwiftUI

// Compiled in a disposable directory by build.sh. No dashboard, SSH or user data.
@main
@MainActor
enum NativeChecks {
    private static func checkWindowFocus() {
        _ = NSApplication.shared
        let window = MonitorWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                                   styleMask: .titled, backing: .buffered, defer: false)
        final class TestButton: NSButton { override var acceptsFirstResponder: Bool { true } }
        let button = TestButton(title: "Test", target: nil, action: nil)
        button.frame = NSRect(x: 10, y: 10, width: 80, height: 24)
        window.contentView!.addSubview(button)
        let field = NSTextField(frame: NSRect(x: 10, y: 60, width: 140, height: 24))
        window.contentView!.addSubview(field)
        precondition(window.makeFirstResponder(button))
        let blank = window.contentView!.convert(NSPoint(x: 225, y: 145), to: nil)
        window.finishPointerAction(previous: button, point: blank)
        precondition(window.firstResponder === window)
        precondition(window.makeFirstResponder(field))
        let editor = window.firstResponder as! NSTextView
        window.finishPointerAction(previous: button, point: blank)
        precondition(window.firstResponder === editor)
        window.finishPointerAction(previous: editor, point: field.convert(NSPoint(x: 25, y: 11), to: nil))
        precondition(window.firstResponder === editor)
        window.finishPointerAction(previous: editor, point: blank)
        precondition(window.firstResponder === window)

        @MainActor final class ToolbarItems: NSObject, NSToolbarDelegate {
            let item = NSToolbarItem(itemIdentifier: .init("Test"))
            func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [item.itemIdentifier] }
            func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [item.itemIdentifier] }
            func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                         willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { item }
        }
        let items = ToolbarItems()
        let toolbar = NSToolbar(identifier: "NativeChecks")
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
        let inner = TestButton(title: "Refresh", target: nil, action: nil)
        host.addSubview(inner)
        items.item.view = host
        toolbar.delegate = items
        window.toolbar = toolbar
        precondition(window.makeFirstResponder(inner) && window.firstResponder === inner)
        precondition(host.focusRingType == .none && inner.focusRingType == .none)
        precondition(window.leaveToolbar() && window.firstResponder === window)
        precondition(window.makeFirstResponder(inner))
        window.finishPointerAction(previous: nil, point: blank)
        precondition(window.firstResponder === window)
    }

    private static func checkCalendarLayout() {
        let today = Date(), yesterday = today.addingTimeInterval(-86_400)
        for zh in [false, true] {
            let title = zh ? "自定义日期" : "Custom dates"
            func size(_ day: Date) -> NSSize {
                let range = CalendarRange(first: today, last: day)
                let fields = CalendarFields(dates: .constant(range), zh: zh, heading: title)
                let view = NSHostingView(rootView: fields.frame(width: 300))
                return view.fittingSize
            }
            let initial = size(today)
            precondition(initial.height > 0 && initial == size(yesterday))
        }
    }

    static func main() async throws {
        signal(SIGPIPE, SIG_IGN)
        checkWindowFocus()
        checkCalendarLayout()
        let folder = Bundle.main.executableURL!.deletingLastPathComponent()
        let service = folder.appendingPathComponent("monitor-service")
        let data = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: data) }
        let config = data.appendingPathComponent("config.json")
        let profile = ServerProfile(host: "demo-node", login: "reader", port: "22",
                                    key: "/example/reader's key", user: "demo")
        precondition(profile.valid && profile.verifyCommand.hasSuffix("-- 'demo-node'"))
        precondition(profile.verifyCommand.contains("-l 'reader'"))
        precondition(profile.terminalCommand(for: "keyPermissions") == "chmod 600 '/example/reader'\\''s key'")
        precondition(profile.terminalCommand(for: "changed") == nil)
        precondition(!ServerProfile(host: "-bad").valid && !ServerProfile(host: "demo", port: "70000").valid)
        precondition(!ServerProfile(host: "demo", home: "/home/..").valid)
        let aliases = ServerProfile.aliases(in: """
            Host "one" two *.invalid !excluded # extra
            Host "two words" "third"
            Host "unfinished
            HostName ignored
            host=one
            """)
        precondition(aliases == ["one", "third", "two"])

        let original = try JSONDecoder().decode(ServerProfile.self, from: JSONEncoder().encode(profile))
        precondition(original.archive.mode == .original)
        for mode in [ArchivePolicy.Mode.original, .compact5, .compact15, .rolling] {
            let saved = ArchivePolicy(mode: mode, days: 3)
            var draft = ArchivePolicy.Draft(saved)
            precondition(draft.policy(from: saved) == saved)
            draft.choice = .summarize
            draft.days = 1
            precondition(draft.policy(from: saved) == ArchivePolicy(mode: mode == .compact15 ? .compact15 : .compact5, days: 1))
            draft.choice = .all
            precondition(draft.policy(from: saved) == ArchivePolicy(days: 3))
        }
        var compact = original
        compact.archive = ArchivePolicy(mode: .compact15, days: 3)
        var managed = Preferences(profiles: [compact], selected: compact.id)
        precondition(managed.saveProfile(original).archive == compact.archive)
        precondition(managed.saveProfile(compact, asNew: true).archive == ArchivePolicy())
        let from = Date(timeIntervalSince1970: 120)
        let to = Date(timeIntervalSince1970: 86400)
        let blank = MonitorStore(demoMode: false, dataDirectory: data.appendingPathComponent("blank"))
        var setup = false
        blank.openSettings = { _ in setup = true }
        blank.start()
        precondition(setup && blank.liveStatus == .unconfigured && blank.profile == nil)
        blank.stop()
        let custom = TrendWindow.dates(from, to).request(pixels: 480)
        precondition(custom.hours == 0 && custom.start == 120 && custom.end == 86400)
        precondition(HistoryRange.days90.rawValue == 2160 && HistoryRange.days30.rawValue == 720)
        let day = CalendarRange(first: from, last: from)
        precondition(day.valid && day.start == Calendar.current.startOfDay(for: from) &&
                     day.end == Calendar.current.date(byAdding: .day, value: 1, to: day.start))
        let singleDay = TrendWindow.dates(day.start, day.end).calendarRange
        precondition(singleDay?.label == Fmt.archiveDay(from) && singleDay?.end == day.end)
        let twoDays = CalendarRange(first: day.start, last: day.end)
        precondition(TrendWindow.dates(twoDays.start, twoDays.end).calendarRange?.label ==
                     Fmt.archiveDay(day.start) + " – " + Fmt.archiveDay(day.end))
        precondition(TrendWindow.preset(.days7).calendarRange == nil && TrendWindow.storageWeek.calendarRange == nil)
        let payload = #"""
        {"history":{"start":0,"end":4000,"cards":{"sample":0},"stats":{"sample_pct":[0,20,100]},
        "points":[{"ts":10,"interval":60,"load_1m":1.25,"devices":{"sample":{"pct":0,"temp":72,"watts":166}}},
        {"ts":3600,"first":3300,"last":3900,"count":11,"interval":60,"gap":true,"devices":{"sample":{"pct":20}},
         "bands":{"sample_pct":[0,100]}}]}}
        """#
        let plot = try JSONDecoder().decode(WorkerMessage.self, from: Data(payload.utf8)).history!
        precondition(plot.series["sample_pct"]?[0]?.mean == 0 && plot.series["sample_pct"]?[1]?.high == 100)
        precondition(plot.series["sample_temp"]?[0]?.mean == 72 && plot.series["load_1m"]?[0]?.mean == 1.25)
        precondition(plot.series["sample_watts"]?[0]?.mean == 166 && plot.series["sample_temp"]?[1] == nil)
        precondition(plot.index(at: 1200) == nil && plot.index(at: 3301) == 1 && plot.index(at: 9) == 0)
        precondition(plot.index(at: 4100) == nil && plot.series["disk_free_gb"]?[0] == nil)
        precondition(TrendValue.diskRange(99_950, 100_000) == 99_945...100_005)
        precondition(TrendValue.diskRange(0, 0) == 0...2)
        precondition(TrendValue.diskRange(480, 480) == 479...481)
        precondition(TrendValue.memoryRange(peak: 457) == 0...500)
        precondition(TrendValue.memoryRange(peak: 0) == 0...1)
        precondition(TrendValue.vramRange(peak: 15.0/1024, capacity: 48) == 0...0.25)
        precondition(TrendValue.vramRange(peak: 19.5, capacity: 48) == 0...24)
        precondition(TrendValue.vramRange(peak: 47.9, capacity: 47.99) == 0...48)
        precondition(TrendValue.vramRange(peak: 49, capacity: 48).upperBound >= 49)
        precondition(TrendValue.vramRange(peak: 0, capacity: nil).upperBound > 0)
        let small = TrendValue(mean: 15.0/1024, low: 0, high: 20.0/1024).vramReading
        precondition(small.amount == "15 MiB" && small.limits == "[0–20]")
        let mixed = TrendValue(mean: 0.75, low: 0.5, high: 1.25).vramReading
        precondition(mixed.amount == "768 MiB" && mixed.limits == "[512–1280]")
        precondition(Fmt.vram(1) == "1 GiB" && Fmt.vram(0) == "0 MiB")
        let devices = try JSONDecoder().decode([GPUMetrics].self, from: Data("""
        [{"index":0,"name":"GPU","util_pct":0,"used_mib":32000,"total_mib":32000},
         {"index":1,"name":"GPU","used_mib":0,"total_mib":32000},
         {"index":2,"uuid":"c","name":"GPU","used_mib":0},
         {"index":3,"uuid":"d","name":"GPU","util_pct":0,"used_mib":2048,"mine_mib":2048}]
        """.utf8))
        precondition(devices[0].utilPct == 0 && devices[0].usedMib == devices[0].totalMib)
        precondition(devices[1].usedMib == 0 && devices[2].totalMib == nil)
        precondition(Fmt.trend(15.0 / 1024) == "0.015" && Fmt.trend(0) == "0")
        let gpuPayload = #"""
        {"start":0,"end":62,"stats":{},"cards":{"b":1,"a":0,"c":2,"d":3},
         "points":[{"ts":1,"devices":{"a":{"gib":3}}},
                   {"ts":61,"count":5,"devices":{"a":{"gib":3,"mine_gib":0,"pct":91},"b":{"pct":60},
                                        "c":{"mine_gib":1,"pct":4},"d":{"pct":0}},
                    "bands":{"c_mine_gib":[0.25,1.75]}}]}
        """#
        let gpuPlot = try JSONDecoder().decode(HistoryResponse.self, from: Data(gpuPayload.utf8))
        precondition(gpuPlot.series["a_mine_gib"]?[0] == nil && gpuPlot.latest("a_mine_gib") == 0)
        precondition(gpuPlot.series["c_mine_gib"]?[1]?.high == 1.75)
        precondition(gpuPlot.coverage("a_mine_gib") == (5,6))
        precondition(gpuPlot.coverage("a_gib") == (6,6))
        precondition(gpuPlot.coverage("b_mine_gib") == (0,6))
        precondition(gpuPlot.deviceIDs == ["a","b","c","d"])
        precondition(gpuPlot.comparison(preferred: []) == ["c","a"])
        precondition(gpuPlot.comparison(preferred: [], live: devices) == ["d","a"])
        precondition(gpuPlot.comparison(preferred: ["d","b"]) == ["d","b"])
        precondition(gpuPlot.comparison(preferred: ["gone","b"]) == ["c","b"])
        precondition(gpuPlot.comparison(preferred: ["a","gone"]) == ["a","c"])
        precondition(plot.comparison(preferred: ["d","b"]) == ["sample"])
        let links = MonitorStore(demoMode: true, dataDirectory: data.appendingPathComponent("links"))
        for target in [TrendTarget.cpu, .memory, .load, .gpu("b")] {
            links.openTrend(target)
            precondition(links.selectedSection == .trends && links.trendTarget == target)
            let expected = target == .gpu("b") ? ["c","b"] : ["c","a"]
            precondition(links.displayedGPUs(gpuPlot) == expected && links.gpuPair.isEmpty)
            links.selectedSection = .overview
            precondition(links.trendTarget == nil && links.displayedGPUs(gpuPlot) == ["c","a"])
        }
        links.openTrend(.gpu("gone"))
        precondition(links.displayedGPUs(plot) == ["sample"])
        let processes = try JSONDecoder().decode(WorkerMessage.self, from: Data(#"""
        {"processes":[
          {"pid":9,"stamp":"a:1","args":"index job","short_cmd":"index","workflow":"100-start-a",
           "cores":2,"rss_gb":1,"active":true,"devices":{"b":{"index":1,"mib":0},"a":{"index":0,"mib":42}}},
          {"pid":11,"stamp":"a:2","short_cmd":"python","cores":1,"rss_gb":2,"active":true,
           "devices":{"a":{"index":0}}},
          {"pid":12,"stamp":"a:3","args":"bash wait.sh","short_cmd":"bash wait.sh","cores":0,"rss_gb":0.02,
           "active":false,"devices":{}}]}
        """#.utf8)).processes!
        precondition(processes[0].cards.map(\.index) == [0,1] && processes[0].vram == 42)
        precondition(processes[1].vram == nil && processes[2].vram == nil)
        precondition(ProcessSort.vram.sorted(processes, ascending: true).first?.pid == 9)
        precondition(ProcessSort.rss.sorted(processes, ascending: false).first?.pid == 11)
        precondition(ProcessSort.cores.sorted(processes, ascending: true).first?.pid == 12)
        let times = try JSONDecoder().decode([RecentWorkflow].self, from: Data(#"""
        [{"name":"example","status":"failed","ended":18000,"last_seen":10000},
         {"name":"example","status":"unknown","ended":18000}]
        """#.utf8))
        precondition(times[0].endLabel(true).contains(" – ") && times[1].endLabel(false).hasPrefix("Observed "))

        // Inspection must preserve order, use new measurements and drop a reused PID.
        func task(_ pid: Int, _ start: String, _ cores: Double, _ status: String = "running") throws -> WorkflowInfo {
            let item = """
            {"pid":\(pid),"start":"\(start)","name":"job","status":"\(status)","cores":\(cores),"rss_gb":1,"elapsed_s":30}
            """
            return try JSONDecoder().decode(WorkflowInfo.self, from: Data(item.utf8))
        }
        let a = try task(100, "start-a", 8), b = try task(200, "start-b", 1)
        let warning = try task(500, "warning", 2, "error")
        let stalled = try task(600, "quiet", 0, "stalled")
        let many = try (1...6).map { try task($0, "live", 1) } + [warning]
        let counts = WorkflowSummary(many)
        precondition(counts.total == 7 && counts.errors == 1 && counts.stalled == 0)
        precondition(counts.counts(false, independent: 2) == "7 workflows · 2 other active processes")
        precondition(WorkflowSummary([]).counts(false, independent: 1) == "1 active process")
        precondition(WorkflowSummary([a]).counts(true, independent: 0) == "1 个工作流")
        precondition(!WorkflowSummary([]).hasWarning && !WorkflowSummary([a,b]).hasWarning)
        precondition(WorkflowSummary([warning]).errors == 1)
        precondition(WorkflowSummary([stalled]).errors == 0 && WorkflowSummary([stalled]).hasWarning)
        let another = try task(501, "warning", 2, "error")
        var jumping = RowInspection()
        let issues = [a, warning, b, another, stalled]
        precondition(jumping.nextIssue("error", in: issues) == warning.id)
        jumping.reveal(warning, in: issues.map(\.id))
        precondition(jumping.nextIssue("error", in: issues.reversed()) == another.id)
        jumping.reveal(another, in: issues.map(\.id))
        precondition(jumping.nextIssue("stalled", in: issues) == stalled.id)
        precondition(jumping.nextIssue("error", in: issues) == warning.id)
        precondition(jumping.nextIssue("error", in: [a,b]) == nil)
        let parallel = try JSONDecoder().decode(WorkflowInfo.self, from: Data("""
        {"pid":5,"name":"jobs","status":"error","cores":1,"rss_gb":1,"elapsed_s":33,
         "cwd":"/work/run","log_file":"/work/run/.logs/run.log",
         "running_jobs":{"render":[6]},"failed_jobs":{"render":[2,4]},
         "gpuSlots":[0,1],"gpuMiB":3072,"finished_steps":6,"total_steps":873}
        """.utf8))
        precondition(parallel.logDisplayPath == "./.logs/run.log" && parallel.logFile == "/work/run/.logs/run.log")
        precondition(parallel.ruleText(failed: false, detail: false) == "render #6")
        precondition(parallel.ruleText(failed: true, detail: true) == "render #2, #4")
        precondition(parallel.gpuLabel == "GPU 0, 1 · 3 GiB" && Fmt.pct(parallel.progressPct) == "0.7%")
        let partial = try JSONDecoder().decode(WorkflowInfo.self, from: Data("""
        {"pid":5,"name":"jobs","status":"error","cores":1,"rss_gb":1,"elapsed_s":33,
         "cwd":"/work/run","log_file":"/work/run-other/out.log",
         "rules":[],"failed_jobs":{"render":[]},"gpuSlots":[1],
         "total_steps":1109}
        """.utf8))
        precondition(partial.logDisplayPath == "/work/run-other/out.log")
        precondition(partial.ruleText(failed: false, detail: false) == nil)
        precondition(partial.ruleText(failed: true, detail: true) == "render")
        precondition(partial.progressPct == nil && partial.steps(false) == "— / 1109 steps")
        precondition(partial.gpuLabel == "GPU 1 · —" && a.gpuLabel == nil && a.steps(true) == "—")
        let current = CurrentTasks(workflows: [a,b], rows: processes)
        precondition(current.processes(matching: "", showAll: false).map(\.pid) == [11])
        precondition(current.processes(matching: "", showAll: true).map(\.pid) == [11,12])
        precondition(current.processes(matching: "12", showAll: false).map(\.pid) == [12])
        precondition(current.members[a.id]?.map(\.pid) == [9] && current.other.map(\.pid) == [11,12])
        precondition(current.workflows(matching: "INDEX").map(\.id) == [a.id])
        precondition(current.workflows(matching: "9").map(\.id) == [a.id])
        precondition(current.other.filter { $0.matches("Wait") && !$0.active }.first?.pid == 12)
        precondition(Fmt.rss(0.25) == "256 MiB" && Fmt.rss(1) == "1 GiB")
        precondition(Fmt.rss(0) == "0 MiB" && Fmt.rss(0.0002) == "<1 MiB" && Fmt.rss(nil) == "—")
        precondition(Fmt.cpuUsage(1, zh: false) == "1 core" && Fmt.cpuUsage(2, zh: true) == "2 核")
        precondition(Fmt.duration(nil, zh: false) == "—" && Fmt.duration(-1, zh: true) == "—")
        let minute = Date(timeIntervalSince1970: 120)
        var batch = CompletionBatch(profile: profile, detail: "one", now: minute)
        precondition(batch.body(false) == "Workflow completed · one")
        precondition(batch.body(true) == "工作流完成 · one")
        precondition(!batch.append(profile: UUID(), now: minute))
        precondition(batch.append(profile: profile.id, now: minute.addingTimeInterval(59.9)))
        precondition(!batch.append(profile: profile.id, now: minute.addingTimeInterval(60)))
        precondition(batch.body(false) == "2 workflows completed" && batch.body(true) == "2 个工作流已完成")
        let busy = try task(200, "start-b", 16), next = try task(300, "start-c", 2)
        var inspection = RowInspection()
        inspection.toggle(b.id, in: [a.id, b.id])
        let refreshed = [next, busy, a]
        inspection.refresh(refreshed.map(\.id))
        let visible = inspection.rows(refreshed)
        precondition(visible.map(\.id) == [a.id, b.id, next.id] && visible[1].cores == 16)
        inspection.toggle(a.id, in: refreshed.map(\.id))
        inspection.toggle(b.id, in: refreshed.map(\.id))
        precondition(inspection.expanded == [a.id] && inspection.rows(refreshed).first?.id == a.id)
        let replacement = try task(a.pid, "new-start", 4)
        inspection.refresh([next.id, replacement.id])
        precondition(inspection.expanded.isEmpty && inspection.rows([next, replacement]).first?.id == next.id)
        let oneDigitDay = Calendar.current.date(from: DateComponents(year: 2026, month: 2, day: 4))!
        precondition(Fmt.archiveDay(oneDigitDay) == "2026-02-04")

        var prefs = Preferences()
        _ = prefs.saveProfile(profile)
        precondition(prefs.active == profile)
        let other = prefs.saveProfile(profile, asNew: true)
        precondition(other.id != profile.id && prefs.active == profile)
        var edited = profile
        edited.name = "Renamed"
        precondition(prefs.saveProfile(edited).id == profile.id)
        edited.host = "another"
        precondition(prefs.saveProfile(edited).id != profile.id && prefs.active?.id == profile.id)
        prefs.removeProfile(profile.id)
        precondition(prefs.selected == nil && prefs.profiles.count == 2)
        try prefs.write(to: config)
        let restored = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: config))
        let attributes = try FileManager.default.attributesOfItem(atPath: config.path)
        precondition(restored == prefs && attributes[.posixPermissions] as? Int == 0o600)

        try checkDiagnostics(in: data)
        let script = #"""
        #!/bin/sh
        read -r request
        echo 'separate warning' >&2
        echo 'invalid'
        printf '{"event":"on'
        printf 'line"}\n{"event":"completed"}\n'
        read -r command
        echo '{"event":"after-close"}'
        """#
        try Data(script.utf8).write(to: service, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: service) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: service.path)
        let worker = Worker()
        var results: [String] = []
        try worker.launch(StartWorker(mode: "test", profile: profile, settings: Monitoring()),
                          in: folder) { event in
            switch event {
            case .decodeError: results.append("bad")
            case .message(let msg):
                results.append(msg.event ?? "unexpected")
                if msg.event == "completed" { worker.close() }
            case .eof(let status): results.append("exit \(status)")
            }
        }
        for _ in 0..<200 {
            if results.last == "exit 0" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(results == ["bad", "online", "completed", "exit 0"])
        precondition(Worker.drain() && !worker.process.isRunning)

        // Exercise the real store with a live fake worker and a saved profile.
        let firstPageRows = (1...20).map {
            #"{"status":"completed","name":"recent-\#($0)","ended":\#(100 - $0)}"#
        }.joined(separator: ",")
        let stream = """
        #!/bin/sh
        read -r request
        echo 'bad line'
        echo '{"state":{"demo":false,"ok":false,"stale":false,"error":"changed","errorKind":"identity","paused":true}}'
        while read -r command; do
          id=$(printf '%s' "$command" | sed -n 's/.*"id":"\\([^"]*\\)".*/\\1/p')
          case "$command" in
            *trends*)
              echo '{"requestID":"00000000-0000-0000-0000-000000000000","historyError":"stale"}'
              hours=$(printf '%s' "$command" | sed -n 's/.*"hours":\\([0-9]*\\).*/\\1/p')
              echo '{"requestID":"'"$id"'","history":{"start":0,"end":'"$((hours * 3600))"',"points":[],"cards":{},"stats":{}}}'
              ;;
            *failed*)
              echo '{"requestID":"'"$id"'","workflows":{"status":"failed","rows":[],"total":0,"page":0,"limit":20}}'
              ;;
            *tasks*)
              echo '{"requestID":"'"$id"'","workflows":{"status":"all","rows":[\(firstPageRows)],"total":147,"page":0,"limit":20}}'
              ;;
            *lastCompleted*)
              echo '{"requestID":"'"$id"'","lastCompleted":{"status":"completed","name":"prior","ended":42}}'
              ;;
            *) echo '{"event":"still-live"}';;
          esac
        done
        """
        try stream.write(to: service, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: service.path)
        try Preferences(profiles: [profile, other], selected: profile.id).write(to: config)
        let store = MonitorStore(demoMode: false, dataDirectory: data)
        var live = false
        store.onEvent = { live = $0.event == "still-live" }
        store.start()
        for _ in 0..<200 {
            if store.state != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.connectionError == nil && store.state?.errorKind == "identity")
        let persisted = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: config))
        precondition(persisted.active == profile)
        await store.manualRefresh()
        for _ in 0..<200 {
            if live { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(live)
        store.selectedSection = .trends
        store.trendWindow = .preset(.days90)
        for _ in 0..<200 {
            if store.plot != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.plot != nil && store.historyError == nil)
        let cached = store.plot?.id
        precondition(store.plot?.end == 90 * 86400)
        store.selectedSection = .storage
        for _ in 0..<200 {
            if store.plot != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.plot?.end == 7 * 86400 && store.trendWindow == .preset(.days90))
        let diskWeek = store.plot?.id
        store.selectedSection = .trends
        precondition(store.plot?.id == cached && !store.loadingHistory)
        store.selectedSection = .storage
        precondition(store.plot?.id == diskWeek && !store.loadingHistory)
        // A disk-only week must not populate the full seven-day chart cache.
        precondition(TrendWindow.storageWeek.request(pixels: 480).diskOnly == true)
        store.trendWindow = .preset(.days7)
        store.selectedSection = .trends
        for _ in 0..<200 {
            if !store.loadingHistory { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.plot != nil && store.plot?.id != diskWeek)
        // Resizing Trends must not change the independent Storage cache.
        store.chartWidth(750)
        store.selectedSection = .storage
        precondition(store.plot?.id == diskWeek && !store.loadingHistory)
        store.chartWidth(480)
        store.trendWindow = .preset(.days90)
        precondition(store.plot?.id == diskWeek)
        let session = store.session
        var renamed = store.preferences
        renamed.profiles[0].name = "Renamed"
        precondition(store.save(renamed) && store.session == session && store.plot?.end == 7 * 86400)
        store.showResults()
        for _ in 0..<200 {
            if store.workflowPage != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.workflowPage?.pageCount == 8)
        store.selectedSection = .trends
        precondition(store.plot?.id == cached && !store.loadingHistory)
        store.state = try JSONDecoder().decode(MonitorState.self, from: Data(#"""
        {"demo":true,"ok":true,"stale":false,"home":"/home/demo",
         "disk_scan":{"path":"/home/demo","scanned_at":99,"entries":[{"name":"~ (total)","gb":256}]},
         "snapshot":{
          "timestamp":100,"sampleID":"sample-1","hostname":"example","user":"demo","load_avg":[],"uptime_s":100,
          "cpu":{"total_cores":8,"busy_pct":25,"mine_cores":0,"others_cores":2},
          "memory":{"total_gb":128,"mine_gb":0,"used_gb":32},
          "disk":{"mount":"/home","homeVolume":true,"total_gb":158600,"free_gb":113,"used_gb":158487,
                  "used_pct":99.93,"threshold":200,"alert":true},
          "workflows":[],"otherCount":0}}
        """#.utf8))
        let reading = store.snapshot!
        precondition(reading.cpu.busyPct == 25 && reading.memory.usedPct == 25)
        precondition(reading.disk.usageLabel == "99.93%")
        precondition(store.state?.homeUsedGb == 256)
        let split = UsageSplit(usedPercent: 75, personal: 4, total: 8)
        precondition(split.mine == 50 && split.used == 75)
        precondition(UsageSplit(usedPercent: 50, personal: 0, total: 8).mine == 0)
        precondition(UsageSplit(usedPercent: 50, personal: nil, total: 8).mine == nil)
        precondition(UsageSplit(usedPercent: 10, personal: 3, total: 8).mine == nil)
        precondition(UsageSplit(usedPercent: 0, personal: 0, total: 0).mine == nil)
        precondition(reading.disk.alertDescription(limit: store.diskThreshold, zh: false) == "87 GiB below limit")
        store.dashboardVisible = false
        store.selectedSection = .overview
        precondition(store.lastCompleted == nil && !store.loadingHistory)
        store.dashboardVisible = true
        for _ in 0..<200 {
            if store.lastCompleted != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.lastCompleted?.name == "prior" && store.workflowPage?.pageCount == 8)
        store.openCurrent(b.id)
        precondition(store.selectedSection == .workflows && store.workflowTarget == b.id && store.taskView == .current)
        for _ in 0..<200 {
            if !store.loadingHistory { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.recentWorkflows.map(\.name) == (1...5).map { "recent-\($0)" })
        store.finishReveal()
        precondition(store.workflowTarget == nil)
        // View all must already have the full page before the next UI frame.
        store.showResults()
        precondition(!store.loadingHistory && store.workflowPage?.rows.count == 20 && store.workflowPage?.pageCount == 8)
        store.tasks(status: "failed")
        for _ in 0..<200 {
            if !store.loadingHistory { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(store.workflowPage?.status == "failed" && store.recentWorkflows.count == 5)
        store.openCurrent()
        store.showResults()
        precondition(store.workflowPage?.rows.last?.name == "recent-20" && !store.loadingHistory)
        store.openCurrent(b.id)
        store.selectedSection = .users
        precondition(store.workflowTarget == nil && store.currentTasks == nil)
        store.userQuery = "other"
        store.userSort = .gpu
        store.openCurrent()
        precondition(store.taskView == .current && store.workflowTarget == nil)
        precondition(store.userSort == .gpu && store.userQuery == "other")
        precondition(TaskView.allCases == [.current, .history])
        precondition(SidebarSection.workflows.title(zh: false) == "Tasks")
        let target=OutcomeTarget(pid: 42, time: 123456)
        var resultsBatch = CompletionBatch(profile: profile, detail: "example", now: minute, outcome: target)
        let nextTarget = OutcomeTarget(pid: 43, time: 123457)
        precondition(resultsBatch.append(profile: profile.id, now: minute, outcome: nextTarget))
        let destination = NoticeRoute(profile:profile.id,event:"completed",outcomes:resultsBatch.outcomes)
        let decoded = try JSONDecoder().decode(NoticeRoute.self, from: JSONEncoder().encode(destination))
        precondition(decoded.outcomes == [target,nextTarget])
        store.navigate(NoticeRoute(profile:profile.id,event:"ruleError",runs:["finished"]))
        precondition(store.notifiedRuns == ["finished"] && store.taskView == .history && store.workflowTarget == nil)
        precondition(store.workflowPage == nil && store.loadingHistory)
        store.navigate(NoticeRoute(profile:profile.id,event:"failed",outcomes:[target]))
        precondition(store.taskView == .history && store.taskFilter == "failed" && store.outcomeTargets == [target])
        store.navigate(NoticeRoute(profile:other.id,event:"disk"))
        precondition(store.selectedSection == .workflows && store.profile?.id == profile.id)
        store.navigate(NoticeRoute(profile:profile.id,event:"disk"))
        precondition(store.selectedSection == .storage)
        store.selectedSection = .overview
        precondition(store.workflowTarget == nil)
        store.historyWasPruned(profile.id)
        precondition(store.plot == nil && store.workflowPage == nil && store.recentWorkflows.isEmpty)
        let history = data.appendingPathComponent("history")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        let db = history.appendingPathComponent(profile.id.uuidString.lowercased() + ".db")
        let kept = history.appendingPathComponent(other.id.uuidString.lowercased() + ".db")
        for file in [db, kept] { try Data().write(to: file) }
        precondition(store.remove(profile.id, deleteHistory: true))
        precondition(!FileManager.default.fileExists(atPath: db.path) && store.liveStatus == .unconfigured)
        precondition(store.remove(other.id, deleteHistory: false))
        precondition(FileManager.default.fileExists(atPath: kept.path))
        store.stop()
        WorkerDiagnostics.flush()
        print("Native profile, configuration, worker, diagnostics and completion checks passed.")
    }

    static func checkDiagnostics(in folder: URL) throws {
        let fm = FileManager.default
        let logs = folder.appendingPathComponent("Diagnostics")
        var reporter = WorkerDiagnostics(folder: folder)
        for raw in [
            #"{"sampled":true,"state":{"demo":false,"ok":true,"stale":false}}"#,
            #"{"sampled":true,"state":{"demo":false,"ok":false,"stale":true,"errorKind":"timeout","error":"private/path"}}"#,
            #"{"sampled":true,"state":{"demo":false,"ok":true,"stale":false}}"#,
            #"{"sampled":true,"state":{"demo":false,"ok":false,"stale":true,"errorKind":"private/path"}}"#,
            #"{"fatal":"private/path","diagnostic":"database"}"#
        ] {
            reporter.observe(try JSONDecoder().decode(WorkerMessage.self, from: Data(raw.utf8)))
        }
        WorkerDiagnostics.flush()
        let files = try fm.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
        let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        precondition(!text.contains("private") && text.split(separator: "\n").map { $0.split(separator: " ").last! } ==
                     ["timeout", "recovered", "sampleFailed", "database"])
        let attrs = try fm.attributesOfItem(atPath: files[0].path)
        precondition(attrs[.posixPermissions] as? Int == 0o600)
        let now = Date()
        let today = logs.appendingPathComponent("\(now.ISO8601Format().prefix(10)).log")
        try WorkerDiagnostics.write(.database, to: logs, now: now.addingTimeInterval(-7 * 86400), rotate: false)
        try Data(repeating: 65, count: 256 * 1024).write(to: today)
        try WorkerDiagnostics.write(.unexpectedExit, to: logs, now: now, rotate: true)
        let entry = try String(contentsOf: today, encoding: .utf8)
        let rotated = try fm.contentsOfDirectory(atPath: logs.path)
        precondition(entry.count < 80 && entry.hasSuffix("unexpectedExit\n") && rotated.count == 1)
    }
}
