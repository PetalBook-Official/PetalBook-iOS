import Testing
import UIKit
import WebKit
@testable import PetalBook

/// The measures are those of an iPhone Duo.
@MainActor struct DuoTests {
    private let closed = CGSize(width: 466, height: 678)
    private let closedSafe = UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 84)
    private let camera = CGRect(x: 382, y: 0, width: 84, height: 174)
    private let open = CGSize(width: 951, height: 669)

    @Test func theColumnStandsUnderTheCameraInTheStrip() {
        #expect(ShellRules.column(closed, safe: closedSafe, edge: .right, reserved: [camera]) == CGRect(x: 382, y: 186, width: 84, height: 458))
        let mirrored = UIEdgeInsets(top: 0, left: 84, bottom: 34, right: 0)
        #expect(ShellRules.column(closed, safe: mirrored, edge: .left, reserved: [camera.offsetBy(dx: -382, dy: 0)])
                == CGRect(x: 0, y: 186, width: 84, height: 458))
        // What is reserved at the foot of the strip is kept clear too.
        #expect(ShellRules.column(closed, safe: closedSafe, edge: .right, reserved: [CGRect(x: 382, y: 600, width: 84, height: 78)])
                == CGRect(x: 382, y: 12, width: 84, height: 588))
        // What is reserved elsewhere is none of its business.
        #expect(ShellRules.column(closed, safe: closedSafe, edge: .right, reserved: [CGRect(x: 0, y: 0, width: 80, height: 90)])?.minY == 12)
    }

    @Test func otherwiseTheBarIsAtTheBottom() {
        #expect(ShellRules.column(closed, safe: closedSafe, edge: nil, reserved: []) == nil)
        #expect(ShellRules.column(closed, safe: closedSafe, edge: .left, reserved: []) == nil, "no strip on that side")
        #expect(ShellRules.column(open, safe: closedSafe, edge: .right, reserved: []) == nil, "a wide window")
        // Too low for five entries of 44 points.
        #expect(ShellRules.column(CGSize(width: 466, height: 439), safe: closedSafe, edge: .right, reserved: [camera]) == nil)
    }

    @Test func theKeyboardHidesTheColumnOnlyWhereItCoversIt() {
        let column = CGRect(x: 382, y: 186, width: 84, height: 458)
        #expect(ShellRules.covers(CGRect(x: 0, y: 400, width: 466, height: 278), column))
        #expect(!ShellRules.covers(CGRect(x: 0, y: 400, width: 382, height: 278), column))
    }

    @Test func whereTheWebViewIs() {
        let column = CGRect(x: 382, y: 186, width: 84, height: 458)
        #expect(ShellRules.webFrame(closed, top: 0, column: column, shared: false) == CGRect(x: 0, y: 0, width: 382, height: 678))
        #expect(ShellRules.webFrame(closed, top: 0, column: column.offsetBy(dx: -382, dy: 0), shared: false) == CGRect(x: 84, y: 0, width: 382, height: 678))
        #expect(ShellRules.webFrame(open, top: 82, column: nil, shared: false) == CGRect(x: 0, y: 82, width: 951, height: 587))
        #expect(ShellRules.webFrame(closed, top: 0, column: column, shared: true) == CGRect(origin: .zero, size: closed))
        #expect(ShellRules.webFrame(open, top: 82, column: nil, shared: true) == CGRect(origin: .zero, size: open))
    }

    private let flat = UIEdgeInsets(top: 82, left: 0, bottom: 34, right: 0)
    private let status = CGRect(x: 807, y: 0, width: 144, height: 82)

    private func insets(_ size: CGSize, _ safe: UIEdgeInsets, top: CGFloat, bottom: CGFloat, shared: Bool = true,
                        reserved: [CGRect] = []) -> ShellInsets {
        ShellRules.insets(shared: shared, size: size, safe: safe, top: top, bottom: bottom, reserved: reserved)
    }

    @Test func notSharedOnlyTheBottomIsCovered() {
        #expect(insets(open, flat, top: 82, bottom: 34, shared: false, reserved: [status]) == ShellInsets(bottom: 34))
        #expect(insets(closed, closedSafe, top: 16, bottom: 34, shared: false, reserved: [camera]) == ShellInsets(bottom: 34))
    }

    @Test func sharedAFlatStatusGivesARowAndACorner() {
        #expect(insets(open, flat, top: 82, bottom: 34, reserved: [status])
                == ShellInsets(top: 82, bottom: 34, row: .init(top: 20, height: 56, right: 144), corner: 26))
        // Upright too.
        let upright = CGSize(width: 669, height: 951)
        #expect(insets(upright, flat, top: 82, bottom: 83, reserved: [CGRect(x: 525, y: 0, width: 144, height: 82)]).row?.right == 144)
        // A third of a point lower than the safe area is the same strip.
        #expect(insets(open, flat, top: 82, bottom: 34, reserved: [CGRect(x: 807, y: 0, width: 144, height: 82.3)]).row?.right == 144)
    }

    @Test func sharedElsewhereThereIsNoRow() {
        #expect(insets(closed, closedSafe, top: 16, bottom: 34, reserved: [camera]) == ShellInsets(top: 16, right: 84, bottom: 34))
        // An iPad's window, and an ordinary iPhone with its island.
        let pad = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
        #expect(insets(CGSize(width: 1024, height: 1366), pad, top: 32, bottom: 20) == ShellInsets(top: 32, bottom: 20))
        let phone = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        #expect(insets(CGSize(width: 402, height: 874), phone, top: 62, bottom: 83, reserved: [CGRect(x: 138, y: 0, width: 126, height: 50)])
                == ShellInsets(top: 62, bottom: 83))
        // What is left of the status beside the page, a moment after the safe area lay it flat.
        #expect(insets(open, flat, top: 82, bottom: 34, reserved: [CGRect(x: 867, y: 0, width: 84, height: 124)]) == ShellInsets(top: 82, bottom: 34))
    }

    @Test func theEventCarriesTheWholeSet() {
        let plain = ShellInsets(bottom: 34).payload
        #expect(Set(plain.keys) == ["top", "right", "bottom", "left"])
        let full = ShellInsets(top: 82, bottom: 34, row: .init(top: 20, height: 56, right: 140), corner: 26).payload
        #expect(full["corner"] as? CGFloat == 26)
        #expect((full["row"] as? [String: CGFloat]) == ["top": 20, "height": 56, "right": 140])
    }

    @Test func sharingIsATruthValue() throws {
        let shell = Shell.make()
        let bridge = shell.bridge
        #expect(ShellBridge.calls.contains("statusbar.share"))
        for payload: [String: Any] in [[:], ["on": 1], ["on": "true"]] {
            #expect(throws: ShellBridge.Refusal.denied, "\(payload)") { try bridge.answer("statusbar.share", payload) }
        }
        _ = try bridge.answer("statusbar.share", ["on": true])
    }

    /// The page asks, hears the whole set once, and is not shared with again after a new document.
    @Test func aPageThatSharesTheStatusBar() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell, web = shell.page.webView
        #expect(try await page.listen() == "1")
        let before = try #require(try await page.heard().last)
        #expect(before["top"] as? Int == 0 && before["row"] == nil)
        let top = shell.view.safeAreaInsets.top
        #expect(web.frame.minY >= top)

        try await page.share(true)
        var events = try await page.heard()
        #expect(web.frame == shell.view.bounds)
        #expect(events.count == (top > 0 || shell.view.safeAreaInsets.right > 0 ? 2 : 1), "one event for the change: \(events)")
        #expect((events.last?["top"] as? Int ?? -1) >= Int(top))
        try await page.share(true)
        #expect(try await page.heard().count == events.count, "nothing changed")

        try await page.share(false)
        events = try await page.heard()
        #expect(web.frame.minY >= top)
        #expect(events.last?["top"] as? Int == 0 && events.last?["row"] == nil)

        try await page.share(true)
        web.reload()
        try await Task.sleep(for: .milliseconds(200))
        try await page.loaded()
        #expect(web.frame.minY >= top)
        #expect(try await page.listen() == "1")
        #expect(try await page.heard().last?["top"] as? Int == 0)
    }

    /// WebKit keeps a page with `viewport-fit=cover` clear of nothing by itself, until an app sets that for it.
    @Test func theScrollViewAddsNoInsetOfItsOwn() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let web = page.shell.page.webView
        #expect(try await page.js("return document.querySelector('meta[name=viewport]').content")?.contains("viewport-fit=cover") == true)
        func check(_ when: Comment) async throws {
            try await Task.sleep(for: .seconds(1))
            #expect(web.scrollView.adjustedContentInset.bottom == 0, when)
            let height = try #require(Double(try await page.js("return String(window.innerHeight)") ?? ""))
            #expect(abs(height - web.frame.height) <= 1, when)
        }
        try await check("loaded")
        try await page.share(true)
        try await check("shared")
        try await page.share(false)
        try await check("shared no more")
    }

    /// The window changes in two steps, as when a Duo opens: one event, with what holds at the end.
    @Test(arguments: ["left alone", "shared again meanwhile", "given up meanwhile", "reloaded meanwhile"])
    func aChangingWindowIsToldOnce(_ meanwhile: String) async throws {
        let page = try await FakePage(edge: .right)
        defer { page.close() }
        let shell = page.shell
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        try await page.share(true)
        try await Task.sleep(for: .seconds(1))
        #expect(try await page.listen() == "1")
        page.window.frame.size.height -= 100
        shell.additionalSafeAreaInsets.left = 5
        page.window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        shell.additionalSafeAreaInsets.right = 91
        page.window.layoutIfNeeded()
        var count = 2
        switch meanwhile {
        case "shared again meanwhile": try await page.share(true)
        case "given up meanwhile": try await page.share(false)
        case "reloaded meanwhile":
            shell.page.webView.reload()
            try await Task.sleep(for: .milliseconds(100))
            try await page.loaded()
            #expect(try await page.listen() == "1")
            count = 1
        default: break
        }
        let events = try await page.heard()
        #expect(events.count == count, "\(events)")
        #expect(events.last.map { $0 as NSDictionary } == shell.insets.payload as NSDictionary)
    }

    /// The trait can come before the new size.
    @Test func theEdgeAloneIsNotToldApart() async throws {
        let page = try await FakePage(edge: nil)
        defer { page.close() }
        let shell = page.shell
        shell.additionalSafeAreaInsets.right = 84
        try await page.share(true)
        shell.set(NavBar(visible: true))
        try await Task.sleep(for: .seconds(1))
        #expect(try await page.listen() == "1")
        shell.systemEdge = { _ in .right }
        shell.view.setNeedsLayout()
        page.window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        shell.additionalSafeAreaInsets.left = 5
        page.window.layoutIfNeeded()
        let column = try #require(shell.column)
        #expect(shell.tabBar.isHidden && !column.isHidden, "the column in place of the bar")
        let events = try await page.heard()
        #expect(events.count == 2, "\(events)")
        shell.systemEdge = { _ in nil }
        shell.view.setNeedsLayout()
        page.window.layoutIfNeeded()
        #expect(column.isHidden && !shell.tabBar.isHidden, "and the bar in place of the column")
    }

    /// What the system reserves can change during the wait, with no layout to say so.
    @Test func whatIsReservedLateStillMovesTheColumn() async throws {
        let page = try await FakePage(edge: .right)
        defer { page.close() }
        let shell = page.shell
        var reserved: [CGRect] = []
        shell.systemReserved = { _ in reserved }
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        try await page.share(true)
        shell.set(NavBar(visible: true))
        try await Task.sleep(for: .seconds(1))
        #expect(try await page.listen() == "1")
        let column = try #require(shell.column)
        shell.additionalSafeAreaInsets.left = 5
        page.window.layoutIfNeeded()
        reserved = [CGRect(x: shell.view.bounds.width - 84, y: 0, width: 84, height: 174)]
        let events = try await page.heard()
        #expect(column.center.y - column.bounds.height / 2 == 186, "under what is reserved")
        #expect(events.count == 2, "\(events)")
    }

    /// An ordinary iPhone turns and brings its keyboard with nothing to wait for.
    @Test func withoutSideBarsASharedPageIsToldAtOnce() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        // Also where the test runs on a Duo.
        shell.hasSideBars = false
        try await page.share(true)
        #expect(try await page.listen() == "1")
        shell.additionalSafeAreaInsets.left = 5
        page.window.layoutIfNeeded()
        #expect(try await page.js("return String(window.heard.length)") == "2")
    }

    /// A Duo that starts open shows no side bar until it is closed, and the first closing already has to wait.
    @Test func aDuoIsKnownFromTheStart() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let duo = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("Duo") == true
        #expect(page.shell.hasSideBars == duo)
    }

    /// A keyboard can stay docked and still leave the column, or come to cover it.
    @Test func theColumnFollowsADockedKeyboard() async throws {
        let page = try await FakePage(edge: .right)
        defer { page.close() }
        let shell = page.shell
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        shell.set(NavBar(visible: true))
        let column = try #require(shell.column)
        #expect(!column.isHidden)
        let screen = page.window.screen
        func keyboard(width: CGFloat) {
            let frame = CGRect(x: 0, y: 400, width: width, height: screen.bounds.height - 400)
            NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: screen,
                                            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: frame,
                                                       UIResponder.keyboardAnimationDurationUserInfoKey: 0.0])
        }
        keyboard(width: screen.bounds.width)
        #expect(column.isHidden, "covered")
        keyboard(width: 200)
        #expect(!column.isHidden, "stops short")
        keyboard(width: screen.bounds.width)
        #expect(column.isHidden, "covered again")
    }

    private func items() -> [UITabBarItem] {
        ["Home", "Search", "New"].map { UITabBarItem(title: $0, image: UIImage(systemName: "house"), selectedImage: UIImage(systemName: "house.fill")) }
    }

    @Test func theColumnShowsTheItemsAndPassesAPressOn() {
        let items = items()
        var pressed: [UITabBarItem] = []
        let column = NavColumn { pressed.append($0) }
        column.show(items, selected: items[0])
        #expect(column.entries.map { $0.title.text } == ["Home", "Search", "New"])
        column.entries[1].sendActions(for: .touchUpInside)
        #expect(pressed == [items[1]])
    }

    @Test func theColumnShowsWhatIsSelectedUnreadAndDimmed() {
        let items = items()
        var pressed: [UITabBarItem] = []
        let column = NavColumn { pressed.append($0) }
        items[1].badgeValue = "99+"
        items[2].accessibilityValue = "Unavailable"
        column.show(items, selected: items[0])
        let entries = column.entries
        guard entries.count == 3 else { return #expect(entries.count == 3) }
        #expect(entries.map { $0.accessibilityTraits.contains(.selected) } == [true, false, false])
        #expect(entries.map { $0.title.textColor } == [.brand, .secondaryLabel, .tertiaryLabel])
        #expect(entries.map { $0.badge.isHidden } == [true, false, true])
        #expect(entries[1].badge.text == "99+" && entries[1].accessibilityValue == "Unread: 99+")
        #expect(entries[2].accessibilityValue == "Unavailable")
        entries[2].sendActions(for: .touchUpInside)
        #expect(pressed == [items[2]], "dimmed, and still pressed")
        items[1].badgeValue = nil
        column.show(items, selected: items[1])
        #expect(column.entries == entries, "the same entries")
        #expect(entries.map { $0.accessibilityTraits.contains(.selected) } == [false, true, false])
        #expect(entries[1].badge.isHidden && entries[1].accessibilityValue == nil)
    }
}

/// The interface in a window of its own, narrow as a phone's.
@MainActor private struct FakePage {
    let shell = Shell.make()
    let window: UIWindow

    init(edge: ScreenSide? = nil) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        shell.systemEdge = { _ in edge }
        window.rootViewController = shell
        window.frame = CGRect(x: 0, y: 0, width: min(scene.screen.bounds.width, 500), height: scene.screen.bounds.height)
        window.isHidden = false
        try await loaded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    func loaded() async throws {
        for _ in 0..<1200 where shell.page.webView.isLoading || shell.page.webView.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .seconds(1))
    }

    func js(_ script: String) async throws -> String? {
        try await shell.page.webView.callAsyncJavaScript(script, contentWorld: .page) as? String
    }

    func share(_ on: Bool) async throws {
        _ = try await js("await petalbookShell.call('statusbar.share', { on: \(on) }); return 'ok'")
    }

    /// The events heard from now on, as they came.
    func listen() async throws -> String? {
        try await js("""
            window.heard = []
            petalbookShell.on('insets', (i) => window.heard.push(i))
            return String(window.heard.length)
            """)
    }

    func heard() async throws -> [[String: Any]] {
        try await Task.sleep(for: .seconds(1))
        let text = try #require(try await js("return JSON.stringify(window.heard)"))
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
    }
}
