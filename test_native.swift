import Foundation

// Compiled in a disposable directory by build.sh. No dashboard, SSH or user data.
@main
@MainActor
enum NativeChecks {
    static func main() async throws {
        signal(SIGPIPE, SIG_IGN)
        let folder = Bundle.main.executableURL!.deletingLastPathComponent()
        let service = folder.appendingPathComponent("monitor-service")
        let data = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: data) }
        let config = data.appendingPathComponent("config.json")
        let profile = ServerProfile(host: "demo-node", login: "reader", port: "22",
                                    key: "/example/reader's key", user: "demo", legacy: true)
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

        var prefs = Preferences()
        _ = prefs.saveProfile(profile)
        precondition(prefs.active == profile)
        let other = prefs.saveProfile(profile, asNew: true)
        precondition(other.id != profile.id && !other.legacy && prefs.active == profile)
        precondition(prefs.finishMigration(profile.id) && !prefs.finishMigration(profile.id))
        var edited = profile
        edited.name = "Renamed"
        precondition(!prefs.saveProfile(edited).legacy)
        edited.host = "another"
        precondition(prefs.saveProfile(edited).id != profile.id && prefs.active?.id == profile.id)
        prefs.removeProfile(profile.id)
        precondition(prefs.selected == nil && prefs.profiles.count == 2)
        try prefs.write(to: config)
        let restored = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: config))
        let attributes = try FileManager.default.attributesOfItem(atPath: config.path)
        precondition(restored == prefs && attributes[.posixPermissions] as? Int == 0o600)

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
        try worker.launch(StartWorker(mode: "test", profile: profile, settings: Monitoring(), source: ""),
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

        // Exercise the real store with a live fake worker and an unchanged legacy profile.
        let stream = """
        #!/bin/sh
        read -r request
        echo '{"migrated":"\(profile.id.uuidString)"}'
        echo 'bad line'
        echo '{"state":{"demo":false,"ok":false,"stale":false,"error":"changed","errorKind":"identity","paused":true}}'
        while read -r command; do echo '{"event":"still-live"}'; done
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
        precondition(persisted.active?.legacy == false)
        await store.manualRefresh()
        for _ in 0..<200 {
            if live { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(live)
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
        print("Native profile, configuration and worker checks passed.")
    }
}
