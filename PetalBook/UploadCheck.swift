#if DEBUG
import UIKit
import WebKit

/// The upload checks of `docs/plan.md` §8, asked for with `-PBUpload <made file>`, against `tools/uploads/server.mjs`.
///
/// It signs in with a test account, makes a new page, and hands one made file to the page's own file input, as the
/// system's file window would: from there on it is Core's upload. The file window itself is not used, as it shows the
/// files of the person whose device it is. A label on the screen says where the upload is, for the UI test.
@MainActor final class UploadCheck {
    private let webView: WKWebView
    private let source: String
    private let name: String
    private let label = UILabel()
    private var peak = 0.0
    private var timer: Timer?

    static func startIfAsked(_ webView: WKWebView) {
        let settings = UserDefaults.standard
        guard let source = settings.string(forKey: "PBUpload") else { return }
        let check = UploadCheck(webView, source: source, name: settings.string(forKey: "PBUploadAs") ?? source)
        Task { await check.run() }
    }

    private init(_ webView: WKWebView, source: String, name: String) {
        self.webView = webView
        self.source = source
        self.name = name
    }

    private func run() async {
        // A device that locks itself ends the check.
        UIApplication.shared.isIdleTimerDisabled = true
        say("preparing")
        for (event, note) in [("left", UIApplication.didEnterBackgroundNotification), ("returned", UIApplication.willEnterForegroundNotification)] {
            // For as long as the app runs.
            _ = NotificationCenter.default.addObserver(forName: note, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.report(["check": event, "appMB": MemoryMeter.footprint()]) }
            }
        }
        do {
            try await prepare()
            try await upload()
        } catch {
            report(["check": "not made", "error": "\(error)"])
            say("not made: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error.localizedDescription)")
        }
    }

    /// Signs in, opens a new page and puts the made file into it, not yet uploaded.
    private func prepare() async throws {
        try await until("the interface") { try await self.js("return location.protocol === 'petalbook:' && document.readyState === 'complete'") as? Bool == true }
        // On a new install iOS first asks for the local network.
        try await until("the server") { try await self.get("/probe/status") != nil }
        let settings = UserDefaults.standard
        let page = try await js("""
            const send = async (url, body) => {
              const answer = await fetch(url, body && { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
              if (!answer.ok) throw new Error(url + ' ' + answer.status)
              return answer.json()
            }
            await send('/api/login', { identifier: user, password })
            const space = (await send('/api/meta')).spaces[0].id
            const page = await send(`/api/spaces/${space}/pages`, { title: 'Upload ' + name })
            return `/s/${space}/p/${page.id}`
            """, ["user": settings.string(forKey: "PBUploadUser") ?? "", "password": settings.string(forKey: "PBUploadPassword") ?? "",
                  "name": name]) as? String
        guard let page, let url = URL(string: page, relativeTo: AppScheme.start) else { throw Failed("no page") }
        webView.load(URLRequest(url: url.absoluteURL))
        try await until("the editor") {
            try await self.js("return location.pathname === path && !!document.querySelector('.ProseMirror[contenteditable=true]') && !!document.querySelector('input[type=file][multiple]')",
                              ["path": page]) as? Bool == true
        }
        // Through the app, as `/probe/` of Debug builds goes.
        _ = try await js("""
            const answer = await fetch('/probe/files/' + source)
            if (!answer.ok) throw new Error('no file ' + source)
            const type = { jpg: 'image/jpeg', mp4: 'video/mp4' }[source.split('.').pop()] ?? 'application/octet-stream'
            window.pbFile = new File([await answer.blob()], name, { type })
            return window.pbFile.size
            """, ["source": source, "name": name])
        try await post("/probe/reset", ["rate": UserDefaults.standard.integer(forKey: "PBUploadRate")])
    }

    private func upload() async throws {
        // What the making of the file took settles first.
        try await Task.sleep(for: .seconds(5))
        let before = MemoryMeter.footprint()
        peak = before
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { self.peak = max(self.peak, MemoryMeter.footprint()) }
        }
        let webPid = webView.value(forKey: "_webProcessIdentifier") as? Int ?? 0
        report(["check": "started", "as": name, "appMB": before, "webPid": webPid])
        let began = ContinuousClock.now
        // The picture button for a picture, "attach file" for the rest.
        _ = try await js("""
            const picture = window.pbFile.type.startsWith('image/')
            const input = document.querySelector(picture ? 'input[type=file][multiple][accept="image/*"]' : 'input[type=file][multiple]:not([accept])')
            const chosen = new DataTransfer()
            chosen.items.add(window.pbFile)
            input.files = chosen.files
            delete window.pbFile
            window.pbSent = true
            input.dispatchEvent(new Event('change', { bubbles: true }))
            """)
        var outcome = "hung"
        var words: [String] = []
        var seen = false
        var quietSince = ContinuousClock.now
        var last = -1
        while ContinuousClock.now - began < .seconds(900) {
            try await Task.sleep(for: .milliseconds(500))
            let line = try await get("/probe/status")
            let received = line?["received"] as? Int ?? 0
            let total = line?["total"] as? Int ?? 0
            if received != last { (last, quietSince) = (received, .now) }
            guard let now = try? await js("""
                const text = (selector) => [...document.querySelectorAll(selector)].map((e) => e.textContent.trim()).filter(Boolean)
                return {
                  alive: window.pbSent === true,
                  waiting: text('.pb-upload-placeholder'),
                  inserted: !!document.querySelector('.ProseMirror a[href*="assets/"], .ProseMirror img[src*="assets/"]'),
                  said: text('[data-sonner-toast], [role=alert]'),
                }
                """) as? [String: Any] else { continue }
            let waiting = now["waiting"] as? [String] ?? []
            for word in (now["said"] as? [String] ?? []) + waiting where !words.contains(word) { words.append(word) }
            seen = seen || !waiting.isEmpty || received > 0
            if now["alive"] as? Bool != true { outcome = "page reloaded"; break }
            if now["inserted"] as? Bool == true { outcome = "done"; break }
            if waiting.isEmpty && (seen || ContinuousClock.now - began > .seconds(30)) { outcome = "failed"; break }
            // Nothing has moved and nothing was said for long.
            if ContinuousClock.now - quietSince > .seconds(240) { break }
            say("sending \(total > 0 ? received * 100 / total : 0)%")
        }
        let seconds = (ContinuousClock.now - began) / .seconds(1)
        timer?.invalidate()
        // What the page or the server does after the end: a message, another attempt.
        try await Task.sleep(for: .seconds(5))
        let after = (try? await js("return [...document.querySelectorAll('[data-sonner-toast], [role=alert]')].map((e) => e.textContent.trim())")) as? [String] ?? []
        for word in after where !word.isEmpty && !words.contains(word) { words.append(word) }
        // Waited for: the test ends the app once it has read the outcome.
        try await post("/probe/report", ["check": "result", "as": name, "outcome": outcome, "seconds": seconds, "said": words,
                                         "webPid": webPid, "appMBBefore": before, "appMBPeak": peak, "appMBAfter": MemoryMeter.footprint()])
        say(outcome)
    }

    private struct Failed: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func js(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
    }

    private func until(_ what: String, _ ready: () async throws -> Bool) async throws {
        for _ in 0..<120 {
            if (try? await ready()) == true { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Failed("waited in vain for \(what)")
    }

    private func address(_ path: String) -> URL { Origin.current.url.appending(path: path) }

    private func get(_ path: String) async throws -> [String: Any]? {
        var request = URLRequest(url: address(path), cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 5
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func post(_ path: String, _ value: [String: Any]) async throws {
        var request = URLRequest(url: address(path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: value)
        _ = try await URLSession.shared.data(for: request)
    }

    private func report(_ value: [String: Any]) { Measuring.report(value) }

    private func say(_ words: String) {
        if label.superview == nil, let window = webView.window {
            label.accessibilityIdentifier = "pb.upload"
            label.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
            label.backgroundColor = .systemYellow
            label.textColor = .black
            label.translatesAutoresizingMaskIntoConstraints = false
            window.addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: window.centerXAnchor),
                                         label.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor)])
        }
        label.text = "upload \(words)"
    }
}
#endif
