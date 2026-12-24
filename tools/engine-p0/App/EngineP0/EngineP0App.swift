import SwiftUI

/// Launch arguments: -op start|measure|save-forever|check|sleep  (none: shows the buttons)
/// Every result is a line of JSON in Documents/results.jsonl.
@main struct EngineP0App: App {
    @State private var runner = Runner()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            List {
                Section {
                    Text(runner.title).font(.headline)
                    Button("Measure") { runner.begin("measure") }
                    Button("Sleep and wake") { runner.begin("sleep") }
                    Button("Check the answered saves") { runner.begin("check") }
                }
                .disabled(runner.busy)
                ForEach(Array(runner.lines.enumerated()), id: \.offset) { Text($1).font(.caption).monospaced() }
            }
            .onAppear { runner.appeared() }
        }
        .onChange(of: phase) { runner.scene($1) }
    }
}

@MainActor @Observable final class Runner {
    var title = "Engine P0"
    var lines: [String] = []
    var busy = false
    private var asleep = false
    private var left: Date?
    private var shown = false
    private let page = Page()

    func appeared() {
        guard !shown else { return }
        shown = true
        let op = UserDefaults.standard.string(forKey: "op")
        // Not during a unit test, which uses the engine itself.
        guard let op, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        if op == "start" {
            // From the start of the process to the first view, and to an open index of 1,000 pages.
            let view = Self.sinceStart()
            #if NO_ENGINE
            note(["op": "start", "engine": false, "viewMs": view])
            #else
            let open = Engine.run("open", pages: 1000)
            note(["op": "start", "engine": true, "viewMs": view, "readyMs": Self.sinceStart(), "openMs": open["openMs"] ?? -1, "count": open["count"] ?? -1])
            #endif
        } else { begin(op) }
    }

    func begin(_ op: String) {
        guard !busy else { return }
        busy = true
        UIApplication.shared.isIdleTimerDisabled = op != "sleep"
        Task {
            switch op {
            case "measure":
                note(await run("git", 0))
                for pages in [1000, 10_000] {
                    for step in ["generate", "index", "open", "search", "save", "index-saving"] {
                        title = "\(pages) pages: \(step)"
                        note(await run(step, pages))
                    }
                }
                do { note(try await page.send(Page.sample)) } catch { note(["op": "page", "error": "\(error)"]) }
                title = "Measured"
            case "save-forever":
                title = "Saving until the app is ended"
                Engine.saveStart()
                return
            case "check":
                note(await run("check", 1000))
                title = "Checked"
            case "index-anew", "index-slices", "recover":
                title = op
                note(await run(op, 10_000))
                title += ": done"
            case "sleep":
                title = "Lock the phone now, and come back after a minute or more"
                asleep = true
                Engine.saveStart()
                return
            default: title = "No operation \(op)"
            }
            busy = false
        }
    }

    func scene(_ phase: ScenePhase) {
        guard asleep else { return }
        if phase == .background { left = .now }
        guard phase == .active, let left else { return }
        asleep = false
        Task {
            // It has to go on saving after it woke, before it is stopped.
            try? await Task.sleep(for: .seconds(2))
            let error = await Task.detached { Engine.saveStop() }.value
            var result = await run("check", 1000)
            result["op"] = "sleep"
            result["awaySeconds"] = Int(Date.now.timeIntervalSince(left))
            result["saving"] = error
            note(result)
            title = "Woke up"
            busy = false
        }
    }

    /// -limits computer: without the phone's limits, to compare.
    private func run(_ op: String, _ pages: Int) async -> [String: Any] {
        let limits = UserDefaults.standard.string(forKey: "limits") == "computer" ? "computer:" : ""
        return await Task.detached { Answer(value: Engine.run(limits + op, pages: pages)) }.value.value
    }

    private func note(_ result: [String: Any]) {
        var result = result
        result["system"] = UIDevice.current.systemVersion
        UIDevice.current.isBatteryMonitoringEnabled = true
        result["battery"] = UIDevice.current.batteryState.rawValue // 1 on battery, 2 charging, 3 full
        result["thermal"] = ProcessInfo.processInfo.thermalState.rawValue
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: .sortedKeys) else { return }
        result["each"] = nil
        lines.insert((try? JSONSerialization.data(withJSONObject: result, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "", at: 0)
        let file = URL.documentsDirectory.appending(path: "results.jsonl")
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        guard let out = try? FileHandle(forWritingTo: file) else { return }
        _ = try? out.seekToEnd()
        try? out.write(contentsOf: data + Data("\n".utf8))
        try? out.close()
    }

    /// Milliseconds since the kernel started the process.
    static func sinceStart() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let start = info.kp_proc.p_starttime
        return Date.now.timeIntervalSince1970 * 1000 - Double(start.tv_sec) * 1000 - Double(start.tv_usec) / 1000
    }
}

private struct Answer: @unchecked Sendable { let value: [String: Any] }
