import GameController
import Testing
import WebKit
@testable import PetalBook

/// `keyboard.hardware`: Core's `apps.md` §7.8.
@MainActor struct DeskKeyboardTests {
    private final class Desk: DeskKeyboard {
        var isConnected = false
    }

    @Test func theEventIsDeclared() {
        for place in [PlaceKind.local, .account] {
            for hasPlaces in [false, true] { #expect(ShellBridge.events(in: place, hasPlaces: hasPlaces).contains("keyboard.hardware")) }
        }
    }

    @Test func thePageHearsWhetherAKeyboardIsOnTheDesk() async throws {
        let desk = Desk()
        desk.isConnected = true
        let shell = Shell.make()
        shell.bridge.desk = desk
        shell.loadViewIfNeeded()
        let web = shell.page.webView
        func run(_ script: String) async throws -> Any? { try await web.callAsyncJavaScript(script, contentWorld: .page) }
        /// The page is there, and was not listened to before.
        func listen() async throws {
            // A call may fail while the document is replaced.
            for _ in 0..<1200 where (try? await run("return !!window.petalbookShell && !window.heard")) as? Bool != true {
                try await Task.sleep(for: .milliseconds(100))
            }
            _ = try await run("""
                window.heard = []
                window.moves = []
                petalbookShell.on('keyboard.hardware', (k) => window.heard.push(JSON.stringify(k)))
                petalbookShell.on('keyboard', (k) => window.moves.push(k.height))
                """)
        }
        /// What was heard once it is at least that much, and a little later: nothing more may follow.
        func heard(_ count: Int) async throws -> [String]? {
            for _ in 0..<200 where (try await run("return window.heard.length") as? Int ?? 0) < count {
                try await Task.sleep(for: .milliseconds(50))
            }
            try await Task.sleep(for: .milliseconds(300))
            return try await run("return window.heard") as? [String]
        }
        func turns(_ connected: Bool) {
            desk.isConnected = connected
            NotificationCenter.default.post(name: connected ? .GCKeyboardDidConnect : .GCKeyboardDidDisconnect, object: nil)
        }
        let (yes, no) = (#"{"present":true}"#, #"{"present":false}"#)

        try await listen()
        #expect(try await heard(1) == [yes])
        turns(true) // Said again, with nothing changed.
        #expect(try await heard(1) == [yes])
        turns(false)
        #expect(try await heard(2) == [yes, no])
        // Off and on again at once: each is told.
        turns(true)
        turns(false)
        turns(true)
        #expect(try await heard(5) == [yes, no, yes, no, yes])
        // The system may still hold the keyboard as it says that it is gone.
        NotificationCenter.default.post(name: .GCKeyboardDidDisconnect, object: nil)
        #expect(try await heard(6) == [yes, no, yes, no, yes, no])
        // Posted on another thread.
        await Task.detached { NotificationCenter.default.post(name: .GCKeyboardDidConnect, object: nil) }.value
        #expect(try await heard(7) == [yes, no, yes, no, yes, no, yes])
        // The same word twice, as where a change crosses the start of the document.
        shell.bridge.send("keyboard.hardware", ["present": true])
        #expect(try await heard(7).map(\.count) == 7)
        // Who listens later is told the last word, and only that.
        #expect(try await run("const all = []; petalbookShell.on('keyboard.hardware', (k) => all.push(k.present)); return all") as? [Bool] == [true])
        // The keyboard on the screen is told of as before.
        #expect(try await run("return window.moves") as? [Int] == [])
        shell.bridge.setKeyboard(KeyboardMove(CGRect(x: 0, y: 500, width: 400, height: 300), over: CGRect(x: 0, y: 0, width: 400, height: 800),
                                              in: CGRect(x: 0, y: 0, width: 400, height: 800), duration: 0.25, curve: 7, began: .now))
        for _ in 0..<200 where (try await run("return window.moves.length") as? Int) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await run("return window.moves") as? [Int] == [300])

        // A new document hears what there is now, also where it is what the last one heard.
        web.reload()
        try await listen()
        #expect(try await heard(1) == [yes])
        // Gone with no word of it, while something of the system covered the app.
        desk.isConnected = false
        shell.bridge.comesToTheFront()
        #expect(try await heard(2) == [yes, no])
        web.reload()
        try await listen()
        #expect(try await heard(1) == [no])
    }
}
