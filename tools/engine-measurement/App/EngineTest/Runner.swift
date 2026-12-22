import Foundation
import Observation
import UIKit

/// Does what the launch arguments say:
///   -mode measure|suspend-commit|suspend-pull|check   (measure)
///   -space small|small-images|big|big-images          (small)
///   -ops all|clone,status,...                         (all)
///   -runs 5   -label name   -server http://mac:8417
///   -atomic YES   write the index and branches in one step
///   -limit 60     longest one run of go-git's history may take, in seconds
/// Without -mode or -space it only looks for an unfinished suspend test.
@MainActor @Observable
final class Runner {
    var title = "Engine test"
    var detail = ""
    var lines: [String] = []

    private var events: [[String: String]] = []
    private var wentAway = false
    private var stressing = false
    private var started = false

    private let documents = URL.documentsDirectory
    private var dir: String { documents.appending(path: "engine").path }
    private var defaults: UserDefaults { .standard }
    private var server: String {
        defaults.string(forKey: "server") ?? defaults.string(forKey: "lastServer")
            ?? Bundle.main.object(forInfoDictionaryKey: "EngineServer") as? String ?? ""
    }

    func scene(_ phase: String) {
        events.append(["phase": phase, "at": Date.now.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)), "doing": Engine.progress()])
        if phase == "background" { wentAway = true }
        // Back from the background during a suspend test: end it and report.
        if phase == "active", wentAway, stressing { Engine.stop() }
    }

    func start() async {
        guard !started else { return }
        started = true
        let poll = Task {
            while !Task.isCancelled {
                detail = Engine.progress()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { poll.cancel() }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }

        if defaults.string(forKey: "server") != nil { defaults.set(server, forKey: "lastServer") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        // A suspend test that was ended from outside is looked at first.
        if Engine.unfinished(dir) { await check(label: "after-relaunch") }

        let mode = defaults.string(forKey: "mode")
        let space = defaults.string(forKey: "space")
        guard mode != nil || space != nil else {
            title = lines.isEmpty ? "Start with launch arguments, for example -space small" : title
            return
        }
        var config: [String: Any] = [
            "server": server, "space": space ?? "small", "dir": dir,
            "runs": defaults.object(forKey: "runs") == nil ? 5 : defaults.integer(forKey: "runs"),
            "atomic": defaults.bool(forKey: "atomic"), "limit": defaults.double(forKey: "limit"),
        ]
        switch mode ?? "measure" {
        case "check":
            await check(label: "check")
        case "suspend-commit", "suspend-pull":
            guard await reach() else { return }
            config["op"] = String(mode!.dropFirst("suspend-".count))
            title = "Leave the app now; come back after a while"
            stressing = true
            wentAway = false
            let request = Request(config)
            let error = await Task.detached { Engine.stress(request.value) }.value
            stressing = false
            if !error.isEmpty { lines.append(error) }
            await check(label: mode!)
        default:
            guard await reach() else { return }
            await measure(config)
        }
    }

    /// Waits until the server answers, which also lets iOS ask for the local network.
    private func reach() async -> Bool {
        guard let url = URL(string: server + "/manifest?space=" + (defaults.string(forKey: "space") ?? "small")) else { return false }
        title = "Waiting for the server"
        for _ in 0..<60 {
            if let (_, response) = try? await URLSession.shared.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200 { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        title = "No answer from the server, or it has no such space"
        return false
    }

    private func measure(_ config: [String: Any]) async {
        let wanted = defaults.string(forKey: "ops") ?? "all"
        let ops = wanted == "all" ? Engine.ops() : wanted.split(separator: ",").map(String.init)
        let space = config["space"] as? String ?? ""
        // The time keeps a later start from writing over what an ended one left.
        let label = "\(defaults.string(forKey: "label") ?? space)-\(Int(Date.now.timeIntervalSince1970))"
        var results: [[String: Any]] = []
        // Saved and sent before and after each operation: an app that iOS ends
        // leaves what came before, and "running" names what it was doing.
        func report(running: String) async {
            await send(label, ["space": space, "runs": config["runs"] ?? 0, "atomic": config["atomic"] ?? false,
                               "device": device(), "running": running,
                               "complete": running.isEmpty && results.count == ops.count,
                               "events": events, "ops": results])
        }
        for (index, op) in ops.enumerated() {
            title = "\(space): \(index + 1) of \(ops.count), \(op)"
            await report(running: op)
            var one = config
            one["op"] = op
            let request = Request(one)
            let result = await Task.detached { Reply(Engine.run(request.value)) }.value.value
            results.append(result)
            let seconds = result["medianSeconds"] as? Double ?? 0
            let peak = result["medianPeakMB"] as? Double ?? 0
            let error = result["error"] as? String
            let note = result["note"] as? String ?? ""
            lines.append(error.map { "\(op): \($0)" } ?? String(format: "%@  %.3f s  %.0f MB  ", op, seconds, peak) + note)
            await report(running: "")
        }
        title = "\(space): done"
    }

    private func check(label: String) async {
        title = "Looking at the repository"
        let dir = dir
        let report = await Task.detached { Reply(Engine.check(dir)) }.value.value
        let opens = report["opens"] as? Bool ?? false
        let problems = report["problems"] as? [String] ?? []
        lines.append("\(label): \(opens ? "opens" : "does not open"), \(problems.count) problems")
        lines.append(contentsOf: problems.prefix(5))
        await send("\(label)-\(Int(Date.now.timeIntervalSince1970))", ["device": device(), "events": events, "report": report])
        title = "Checked"
    }

    private func send(_ name: String, _ value: [String: Any]) async {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return }
        let folder = documents.appending(path: "results")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: name + ".json"), options: .atomic)
        guard let url = URL(string: server + "/results?name=" + name) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let response = try? await URLSession.shared.upload(for: request, from: data).1
        if (response as? HTTPURLResponse)?.statusCode != 200 { lines.append("\(name): not sent, kept in Documents") }
    }

    private var build: String {
        #if DEBUG
        "Debug"
        #else
        "Release"
        #endif
    }

    private func device() -> [String: Any] {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return [
            "model": ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"].map { "simulator " + $0 } ?? model,
            "system": UIDevice.current.systemVersion,
            "memoryGB": Double(ProcessInfo.processInfo.physicalMemory) / 1e9,
            "availableMB": Double(os_proc_available_memory()) / 1e6,
            "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
            "build": build,
            "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
        ]
    }
}

/// JSON values on their way to and from a background task.
private struct Request: @unchecked Sendable {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
}
private typealias Reply = Request
