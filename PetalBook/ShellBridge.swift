import UIKit
import WebKit

/// `window.petalbookShell`, the contract with the web: Core's `docs/design/apps.md` §7. Only what is made is listed.
@MainActor final class ShellBridge: NSObject, WKScriptMessageHandlerWithReply {
    enum Refusal: String, Error { case unsupported, denied, failed }

    /// Without the entries there is no bar to draw: the web then draws its own.
    static let calls = ["shell.info", "link.openExternal", "theme.set", "app.ready"] + (NavEntry.all.isEmpty ? [] : ["nav.bar"])
    nonisolated static let events = ["nav.select", "insets"]
    private static let handler = "petalbookShell"
    private static let emit = "petalbookShellEmit"
    private static let starts = "document.starts"

    weak var shell: ShellController?
    /// The first screen of the interface is there.
    var ready: () -> Void = {}
    private var inset: CGFloat?

    private static let script = """
        (() => {
          const port = webkit.messageHandlers.\(handler)
          const handlers = {}
          let insets = null
          const emit = (name, payload) => {
            if (name === 'insets') insets = payload
            for (const handler of [...(handlers[name] ?? [])]) handler(payload)
          }
          Object.defineProperty(window, '\(emit)', { value: emit })
          const shell = {
            bridge: 1, platform: 'ios', os: 'ios', place: 'account',
            calls: Object.freeze(\(calls)), events: Object.freeze(\(events)),
            call: async (name, payload) => {
              const answer = await port.postMessage({ name: String(name), payload: payload ?? {} })
              if (answer.code) throw { code: answer.code, message: answer.code }
              return answer.result
            },
            on: (name, handler) => {
              const all = (handlers[name] ??= new Set())
              all.add(handler)
              if (name === 'insets' && insets) handler(insets)
              return () => void all.delete(handler)
            },
          }
          Object.defineProperty(window, 'petalbookShell', { value: Object.freeze(shell) })
          // A new document: the bar goes until it is asked for, and the page hears what the shell covers.
          port.postMessage({ name: '\(starts)', payload: {} }).then((a) => { if (a.result) emit('insets', a.result) })
        })()
        """

    func add(to configuration: WKWebViewConfiguration) {
        let content = configuration.userContentController
        content.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addScriptMessageHandler(self, contentWorld: .page, name: Self.handler)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let frame = message.frameInfo
        do {
            // A page that was left may still speak.
            guard message.webView === shell?.page.webView, Self.mayCall(isMainFrame: frame.isMainFrame, scheme: frame.securityOrigin.protocol, host: frame.securityOrigin.host), let body = message.body as? [String: Any], let name = body["name"] as? String,
                  let payload = body["payload"] as? [String: Any] else { throw Refusal.denied }
            return (["result": try answer(name, payload)], nil)
        } catch {
            return (["code": (error as? Refusal ?? .failed).rawValue], nil)
        }
    }

    /// Only the interface in the app, never a frame in it.
    nonisolated static func mayCall(isMainFrame: Bool, scheme: String, host: String) -> Bool {
        isMainFrame && scheme == AppScheme.scheme && host == "app"
    }

    func answer(_ name: String, _ payload: [String: Any]) throws -> Any {
        switch name {
        case "shell.info":
            #if DEBUG
            let channel = "development"
            #else
            let channel = "release"
            #endif
            return ["app": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "", "bridge": 1, "os": "ios", "channel": channel]
        case "link.openExternal":
            guard let text = payload["url"] as? String, text.utf8.count <= 4096, let url = URL(string: text), let page = shell?.page else { throw Refusal.denied }
            guard page.openOutside(url) else { throw Refusal.denied }
        case "nav.bar":
            guard let active = payload["active"] as? String, NavEntry.all.contains(where: { $0.id == active }),
                  let visible = Self.bool(payload["visible"]), let canCreate = Self.bool(payload["canCreate"]),
                  Self.bool(payload["unread"]) == nil, let unread = payload["unread"] as? Int, unread >= 0 else { throw Refusal.denied }
            shell?.set(NavBar(active: active, visible: visible, unread: unread, canCreate: canCreate))
        case "theme.set":
            guard let theme = (payload["mode"] as? String).flatMap(Theme.init) else { throw Refusal.denied }
            shell?.set(theme)
        case "app.ready":
            ready()
        case Self.starts:
            shell?.documentStarts()
            inset = shell?.bottomInset
            return Self.insets(inset ?? 0)
        default:
            throw Refusal.unsupported
        }
        return NSNull()
    }

    /// A number is not a truth value, though both arrive as `NSNumber`.
    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func insets(_ bottom: CGFloat) -> [String: Any] { ["top": 0, "right": 0, "bottom": bottom, "left": 0] }

    func setInset(_ bottom: CGFloat) {
        guard bottom != inset else { return }
        inset = bottom
        send("insets", Self.insets(bottom))
    }

    func send(_ event: String, _ payload: [String: Any]) {
        shell?.page.webView.callAsyncJavaScript("window.\(Self.emit)?.(name, payload)", arguments: ["name": event, "payload": payload], in: nil, in: .page)
    }
}
