#if DEBUG
import Foundation
import WebKit

/// Test aids of Debug builds for `docs/packaged-web.md`.
@MainActor enum Measuring {
    static let processStart: Double = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&name, 4, &info, &size, nil, 0)
        let time = info.kp_proc.p_starttime
        return Double(time.tv_sec) * 1000 + Double(time.tv_usec) / 1000
    }()

    /// To the test server's list of results.
    static func report(_ result: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: result) else { return }
        var request = URLRequest(url: Origin.current.url.appending(path: "/probe/report"))
        request.httpMethod = "POST"
        request.httpBody = body
        URLSession.shared.dataTask(with: request).resume()
    }
}

@MainActor final class MemoryMeter {
    static let shared = MemoryMeter()
    private var peak = 0.0
    private var timer: Timer?

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// The app's own memory now, and the most since the last time it was asked. The web's process is not in it.
    func report() -> String {
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
                MainActor.assumeIsolated { Self.shared.peak = max(Self.shared.peak, Self.footprint()) }
            }
        }
        let now = Self.footprint()
        defer { peak = now }
        return "{\"now\": \(now), \"peak\": \(max(peak, now))}"
    }
}

/// Says when something of the page is first seen, counted from the start of the app's process.
@MainActor final class StartMeter: NSObject, WKScriptMessageHandler {
    private static let script = """
        (() => {
          const fault = (what) => webkit.messageHandlers.start.postMessage({ what: 'fault: ' + what, at: performance.timeOrigin + performance.now() })
          addEventListener('error', (e) => fault(e.message || (e.target && (e.target.src || e.target.href))), true)
          addEventListener('unhandledrejection', (e) => fault(String(e.reason)))
          addEventListener('securitypolicyviolation', (e) => fault(e.violatedDirective + ' ' + e.blockedURI))
          const tell = (what, at) => webkit.messageHandlers.start.postMessage({ what, at: performance.timeOrigin + at })
          new PerformanceObserver((l) => l.getEntries().forEach((e) => e.name === 'first-contentful-paint' && tell('paint', e.startTime)))
            .observe({ type: 'paint', buffered: true })
          const look = () => {
            const root = document.getElementById('root')
            if (root && root.querySelector('input, a[href], button') && root.innerText.trim())
              requestAnimationFrame(() => setTimeout(() => tell('usable', performance.now())))
            else requestAnimationFrame(look)
          }
          look()
        })()
        """

    static func add(to configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(StartMeter(), name: "start")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let what = body["what"] as? String, let at = body["at"] as? Double else { return }
        Measuring.report(["check": "start", "from": message.frameInfo.securityOrigin.protocol, "what": what, "ms": Int(at - Measuring.processStart)])
    }
}
#endif
