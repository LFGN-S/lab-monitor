import AppKit
import Darwin
#if DESKTOP
import WebKit
import UserNotifications
#endif

typealias Reading = [String: Any]

private func gib(_ value: Double) -> String {
    value >= 1024 ? String(format: "%.2f TiB", value / 1024) : String(format: "%.1f GiB", value)
}

// Labels belong to a read-only view so AppKit doesn't dim them as disabled actions.
final class Readings: NSView {
    override var isFlipped: Bool { true }
    private var y: CGFloat = 4
    private let inset: CGFloat = 14
    private var right: CGFloat { bounds.width - inset }

    private func label(_ text: String, from x: CGFloat, to end: CGFloat,
                       trailing: Bool = false, color: NSColor = .labelColor,
                       size: CGFloat = 13, weight: NSFont.Weight = .regular) {
        let field = NSTextField(labelWithString: text)
        field.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.alignment = trailing ? .right : .left
        field.lineBreakMode = .byTruncatingTail
        field.frame = NSRect(x:x, y:y+4, width:end-x, height:19)
        addSubview(field)
    }

    private func row(_ symbol: String, _ text: String, _ value: String,
                     detail: String? = nil, warning: Bool = false) {
        let icon = NSImageView(frame:NSRect(x:inset, y:y+5, width:16, height:16))
        icon.image = NSImage(systemSymbolName:symbol, accessibilityDescription:nil)
        icon.contentTintColor = warning ? .systemOrange : .secondaryLabelColor
        addSubview(icon)
        label(text, from:inset+23, to:detail == nil ? 176 : 114)
        if let detail {
            label(detail, from:114, to:right-67, trailing:true, color:.secondaryLabelColor)
        }
        label(value, from:detail == nil ? 176 : right-66, to:right,
              trailing:true, color:warning ? .systemRed : .labelColor, weight:.medium)
        y += 26
    }

    private func separator() {
        let line = NSBox(frame:NSRect(x:inset, y:y+4, width:right-inset, height:1))
        line.boxType = .separator
        addSubview(line)
        y += 11
    }

    init(_ snap: Reading, zh: Bool, cpu: String, demo: Bool) {
        super.init(frame:NSRect(x:0, y:0, width:304, height:1))
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        let stamp = (snap["timestamp"] as? Double).map { clock.string(from: Date(timeIntervalSince1970:$0)) } ?? "—"
        let host = snap["hostname"] as? String ?? "Server"
        label((demo ? "Demo · " : "") + host, from:inset, to:192, weight:.semibold)
        label(stamp, from:192, to:right, trailing:true, color:.secondaryLabelColor, size:12)
        y += 24
        separator()
        row("cpu", zh ? "CPU 使用率" : "CPU usage", cpu)
        if let mem = snap["memory"] as? Reading, let free = mem["free_gb"] as? Double {
            row("memorychip", zh ? "可用内存" : "Available RAM", gib(free))
        }
        if let disk = snap["disk"] as? Reading, let space = disk["free_gb"] as? Double {
            let low = disk["alert"] as? Bool == true
            row(low ? "exclamationmark.triangle.fill" : "internaldrive",
                zh ? "磁盘剩余" : "Disk free", gib(space), warning:low)
        }
        separator()
        let cards = snap["gpus"] as? [Reading] ?? []
        if cards.isEmpty { row("square.grid.2x2", "GPU", zh ? "不可用" : "Unavailable") }
        for card in cards {
            let index = card["index"] as? Int ?? 0
            let usage = (card["util_pct"] as? Double).map { String(format:"%.0f%%", $0) } ?? "—"
            let vram = (card["used_mib"] as? Double).map {
                $0 < 1024 ? String(format:"%.0f MiB", $0) : gib($0 / 1024)
            } ?? "—"
            row("square.grid.2x2", "GPU \(index)", usage, detail:(zh ? "显存 " : "VRAM ") + vram)
        }
        separator()
        let count = (snap["workflows"] as? [Any])?.count ?? 0
        row("point.3.connected.trianglepath.dotted", "Snakemake", zh ? "\(count) 个运行中" : "\(count) active")
        setFrameSize(NSSize(width:bounds.width,height:y+2))
    }

    required init?(coder: NSCoder) { fatalError() }
}

let app = NSApplication.shared
#if DESKTOP
let demoMode = CommandLine.arguments.contains("--demo")
let port = demoMode ? 18756 : 8765
let base = URL(string:"http://127.0.0.1:\(port)/")!
#else
app.setActivationPolicy(.accessory)
let base = URL(string: "http://127.0.0.1:" + CommandLine.arguments[1])!
let parent = Int32(CommandLine.arguments[2])!
#endif
let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
item.button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Lab Monitor")
item.button?.imagePosition = .imageOnly

final class Monitor: NSObject {
    var fetching = false
    var zh = false
    @objc func openDashboard() {
        #if DESKTOP
        desktop.show()
        #else
        NSWorkspace.shared.open(base)
        #endif
    }

    func display(_ state: Reading?) {
        if let lang = (state?["options"] as? Reading)?["lang"] as? String { zh = lang == "zh" }
        let menu = NSMenu()
        let summary = NSMenuItem()
        let demo = state?["demo"] as? Bool == true
        if state?["ok"] as? Bool == true, let snap = state?["snapshot"] as? Reading,
           let cpu = snap["cpu"] as? Reading, let pct = cpu["busy_pct"] as? Double {
            let estimate = cpu["estimated"] as? Bool == true ? "~" : ""
            let low = (snap["disk"] as? Reading)?["alert"] as? Bool == true
            let value = estimate + String(format:"%.1f%%",pct)
            item.button?.toolTip = (demo ? "Demo · " : "") + "CPU " + value + (low ? (zh ? " · 磁盘空间不足" : " · Low disk space") : "")
            summary.view = Readings(snap, zh:zh, cpu:value, demo:demo)
        } else {
            let stale = state?["stale"] as? Bool == true
            let message = stale ? (zh ? "数据过期" : "Stale data") : (zh ? "连接中断" : "Disconnected")
            item.button?.toolTip = message
            let field = NSTextField(labelWithString: "  " + message)
            field.textColor = .systemRed
            field.frame = NSRect(x:0,y:0,width:210,height:24)
            summary.view = field
        }
        menu.addItem(summary)
        menu.addItem(.separator())
        menu.addItem(withTitle: zh ? "打开监测面板" : "Open dashboard", action: #selector(Monitor.openDashboard), keyEquivalent: "").target = self
        item.menu = menu
    }

    func refresh() {
        #if !DESKTOP
        if getppid() != parent { app.terminate(nil); return }
        #endif
        guard !fetching else { return }
        fetching = true
        let request = URLRequest(url: base.appendingPathComponent("api/snapshot"), timeoutInterval: 4)
        URLSession.shared.dataTask(with: request) { data, _, _ in
            DispatchQueue.main.async {
                self.fetching = false
                self.display((try? JSONSerialization.jsonObject(with: data ?? Data())) as? Reading)
            }
        }.resume()
    }
}
let monitor = Monitor()
#if DESKTOP
final class Desktop: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKScriptMessageHandler, UNUserNotificationCenterDelegate {
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1190,height:820),
                          styleMask:[.titled,.closable,.miniaturizable,.resizable], backing:.buffered, defer:false)
    let web = WKWebView()
    let spinner = NSProgressIndicator()
    let service = Process()
    let resources = Bundle.main.resourceURL!
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects/lab-monitor")
    var quitting = false

    func show() {
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps:true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu()
        func add(_ title: String, _ commands: [(String, Selector, String)]) {
            let menu = NSMenu(title:title)
            bar.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu = menu
            for (label, action, shortcut) in commands {
                menu.addItem(withTitle:label,action:action,keyEquivalent:shortcut)
            }
        }
        add("Lab Monitor",[("Quit Lab Monitor", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit",[("Copy",#selector(NSText.copy(_:)),"c"),("Select All",#selector(NSText.selectAll(_:)),"a")])
        add("Window",[("Close",#selector(NSWindow.performClose(_:)),"w"),
                      ("Minimize",#selector(NSWindow.performMiniaturize(_:)),"m"),
                      ("Reload",#selector(WKWebView.reload(_:)),"r")])
        app.mainMenu = bar
        window.title = demoMode ? "Lab Monitor · Demo" : "Lab Monitor"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width:400,height:420)
        if let screen = NSScreen.main {
            let size = screen.visibleFrame.size
            window.setContentSize(NSSize(width:min(1190,size.width-60),height:min(820,size.height-90)))
        }
        window.center()
        window.setFrameAutosaveName(demoMode ? "Demo" : "Dashboard")
        web.navigationDelegate = self
        web.configuration.userContentController.add(self,name:"preferences")
        spinner.style = .spinning
        spinner.frame = NSRect(x:0,y:0,width:30,height:30)
        if let content = window.contentView {
            spinner.setFrameOrigin(NSPoint(x:content.bounds.midX-15,y:content.bounds.midY-15))
            spinner.autoresizingMask = [.minXMargin,.maxXMargin,.minYMargin,.maxYMargin]
            content.addSubview(spinner)
        }
        spinner.startAnimation(nil)
        show()
        connect(0)
    }

    func connect(_ attempt: Int) {
        let request = URLRequest(url:base.appendingPathComponent("api/identity"),timeoutInterval:1)
        URLSession.shared.dataTask(with:request) { data, _, error in
            DispatchQueue.main.async {
                if self.quitting { return }
                if let data, let identity = (try? JSONSerialization.jsonObject(with:data)) as? Reading,
                   identity["app"] as? String == "lab-monitor",
                   identity["demo"] as? Bool == demoMode,
                   let root = identity["root"] as? String,
                   root == self.resources.path || root == self.project.path {
                    self.spinner.stopAnimation(nil)
                    self.window.contentView = self.web
                    self.web.load(URLRequest(url:base))
                    if root == self.resources.path {
                        item.isVisible = true
                        monitor.refresh()
                        Timer.scheduledTimer(withTimeInterval:10,repeats:true) { _ in monitor.refresh() }
                    }
                    return
                }
                guard error != nil, attempt < 200 else {
                    self.fail("Cannot verify Lab Monitor on port \(port).")
                    return
                }
                if attempt == 0 {
                    do { try self.startService() }
                    catch { self.fail(error.localizedDescription); return }
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { self.connect(attempt+1) }
            }
        }.resume()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler complete: @escaping (UNNotificationPresentationOptions) -> Void) {
        complete([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler complete: @escaping () -> Void) {
        DispatchQueue.main.async { self.show(); complete() }
    }

    func routeNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let pipe = Pipe()
        service.standardOutput = pipe
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            let reader = pipe.fileHandleForReading
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { return }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 10) {
                    let line = pending.prefix(upTo: end)
                    pending.removeSubrange(...end)
                    guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String:String],
                          let text = event["notification"] else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = "Lab Monitor"
                    content.body = text
                    let request = UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil)
                    center.requestAuthorization(options:[.alert]) { allowed, _ in
                        if allowed { center.add(request) }
                    }
                }
            }
        }
        center.requestAuthorization(options:[.alert]) { _,error in
            if let error { NSLog("Notification authorization failed: %@", error.localizedDescription) }
        }
    }

    func startService() throws {
        let fm = FileManager.default
        let support = try fm.url(for:.applicationSupportDirectory,in:.userDomainMask,
                                 appropriateFor:nil,create:true).appendingPathComponent("Lab Monitor")
        let folder = demoMode ? fm.temporaryDirectory.appendingPathComponent("LabMonitorDemo") : support
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let legacy = project.appendingPathComponent("lab_monitor.db")
        let db = !demoMode && fm.fileExists(atPath:legacy.path) ? legacy : folder.appendingPathComponent("lab_monitor.db")
        service.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("monitor-service")
        service.currentDirectoryURL = folder
        service.arguments = ["--port",String(port),"--db",db.path] + (demoMode ? ["--demo"] : [])
        service.terminationHandler = { _ in
            DispatchQueue.main.async {
                if !self.quitting { self.fail("The local monitoring service stopped.") }
            }
        }
        if !demoMode { routeNotifications() }
        try service.run()
    }

    func fail(_ reason: String) {
        guard !quitting else { return }
        quitting = true
        let alert = NSAlert()
        alert.messageText = "Lab Monitor"
        alert.informativeText = reason
        alert.runModal()
        app.terminate(nil)
    }

    func userContentController(_ controller:WKUserContentController, didReceive message:WKScriptMessage) {
        if service.isRunning { monitor.refresh() }
    }

    func webView(_ webView:WKWebView, decidePolicyFor action:WKNavigationAction,
                 decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        let url = action.request.url
        decisionHandler(url?.scheme == base.scheme && url?.host == base.host && url?.port == port ? .allow : .cancel)
    }

    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows:Bool) -> Bool {
        show()
        return true
    }

    func applicationWillTerminate(_ notification:Notification) {
        quitting = true
        if service.isRunning { service.terminate() }
    }
}
let desktop = Desktop()
app.setActivationPolicy(.regular)
item.isVisible = false
app.delegate = desktop
#else
monitor.refresh()
Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in monitor.refresh() }
#endif
app.run()
