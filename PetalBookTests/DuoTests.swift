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

    @Test func theStripIsBesideThePage() {
        #expect(ShellRules.strip(closed, safe: closedSafe, edge: .right) == CGRect(x: 382, y: 0, width: 84, height: 678))
        let mirrored = UIEdgeInsets(top: 0, left: 84, bottom: 34, right: 0)
        #expect(ShellRules.strip(closed, safe: mirrored, edge: .left) == CGRect(x: 0, y: 0, width: 84, height: 678))
    }

    @Test func otherwiseTheBarIsAtTheBottom() {
        #expect(ShellRules.strip(closed, safe: closedSafe, edge: nil) == nil)
        #expect(ShellRules.strip(closed, safe: closedSafe, edge: .left) == nil, "no strip on that side")
        #expect(ShellRules.strip(open, safe: closedSafe, edge: .right) == nil, "a wide window")
    }

    @Test func thePageKeepsClearOfTheSide() {
        let right = CGRect(x: 382, y: 0, width: 84, height: 678), left = right.offsetBy(dx: -382, dy: 0)
        let mirrored = UIEdgeInsets(top: 0, left: 84, bottom: 34, right: 0)
        #expect(ShellRules.side(closed, safe: closedSafe, edge: .right) == right)
        #expect(ShellRules.side(closed, safe: closedSafe, edge: nil) == right)
        #expect(ShellRules.side(closed, safe: mirrored, edge: nil) == left)
        #expect(ShellRules.side(closed, safe: closedSafe, edge: .left) == right, "the edge of a moment ago")
        #expect(ShellRules.side(open, safe: closedSafe, edge: nil) == nil, "a wide window")
        // An ordinary iPhone: upright, and a small one on its side, whose page keeps clear by itself.
        #expect(ShellRules.side(CGSize(width: 402, height: 874), safe: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0), edge: nil) == nil)
        #expect(ShellRules.side(CGSize(width: 693, height: 320), safe: UIEdgeInsets(top: 0, left: 44, bottom: 21, right: 44), edge: nil) == nil)
    }

    @Test func theKeyboardHidesTheBarInTheStripOnlyWhereItCoversIt() {
        let strip = CGRect(x: 382, y: 0, width: 84, height: 678)
        #expect(ShellRules.covers(CGRect(x: 0, y: 400, width: 466, height: 278), strip))
        #expect(!ShellRules.covers(CGRect(x: 0, y: 400, width: 382, height: 278), strip))
    }

    @Test func whereTheWebViewIs() {
        let strip = CGRect(x: 382, y: 0, width: 84, height: 678)
        #expect(ShellRules.webFrame(closed, top: 0, side: strip, shared: false) == CGRect(x: 0, y: 0, width: 382, height: 678))
        #expect(ShellRules.webFrame(closed, top: 0, side: strip.offsetBy(dx: -382, dy: 0), shared: false) == CGRect(x: 84, y: 0, width: 382, height: 678))
        #expect(ShellRules.webFrame(open, top: 82, side: nil, shared: false) == CGRect(x: 0, y: 82, width: 951, height: 587))
        #expect(ShellRules.webFrame(closed, top: 0, side: strip, shared: true) == CGRect(origin: .zero, size: closed))
        #expect(ShellRules.webFrame(open, top: 82, side: nil, shared: true) == CGRect(origin: .zero, size: open))
    }

    private let flat = UIEdgeInsets(top: 82, left: 0, bottom: 34, right: 0)
    private let status = CGRect(x: 807, y: 0, width: 144, height: 82)

    private func insets(_ size: CGSize, _ safe: UIEdgeInsets, top: CGFloat, bottom: CGFloat, shared: Bool = true,
                        reserved: [CGRect] = [], beside: UIEdgeInsets? = nil) -> ShellInsets {
        ShellRules.insets(shared: shared, size: size, safe: safe, top: top, bottom: bottom, reserved: reserved, beside: beside)
    }

    @Test func notSharedOnlyTheBottomIsCovered() {
        #expect(insets(open, flat, top: 82, bottom: 34, shared: false, reserved: [status]) == ShellInsets(bottom: 34))
        #expect(insets(closed, closedSafe, top: 16, bottom: 34, shared: false, reserved: [camera]) == ShellInsets(bottom: 34))
    }

    @Test func sharedAFlatStatusGivesARowAndACorner() {
        // As an open Duo says it, iOS 27.3.
        let beside = UIEdgeInsets(top: 82, left: 16, bottom: 34, right: 16)
        #expect(insets(open, flat, top: 82, bottom: 34, reserved: [status], beside: beside)
                == ShellInsets(top: 82, bottom: 34, row: .init(top: 20, height: 56, right: 144), corner: 16))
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
        #expect(insets(CGSize(width: 402, height: 874), phone, top: 62, bottom: 83, reserved: [CGRect(x: 0, y: 0, width: 402, height: 54)])
                == ShellInsets(top: 62, bottom: 83))
        // What is left of the status beside the page, a moment after the safe area lay it flat.
        #expect(insets(open, flat, top: 82, bottom: 34, reserved: [CGRect(x: 867, y: 0, width: 84, height: 124)]) == ShellInsets(top: 82, bottom: 34))
    }

    @Test func roundCornersOfNoDevice() {
        // Very round, at one side more than at the other, square, and not said at all.
        for (beside, corner) in [(UIEdgeInsets(top: 82, left: 90, bottom: 34, right: 90), 90), (UIEdgeInsets(top: 82, left: 0, bottom: 34, right: 40.2), 41),
                                 (flat, 0), (nil, 0)] as [(UIEdgeInsets?, CGFloat)] {
            #expect(insets(open, flat, top: 82, bottom: 34, reserved: [status], beside: beside).corner == corner)
        }
        // What is covered at a side anyway counts once.
        let covered = UIEdgeInsets(top: 82, left: 50, bottom: 34, right: 0)
        #expect(insets(open, covered, top: 82, bottom: 34, reserved: [status], beside: UIEdgeInsets(top: 82, left: 50, bottom: 34, right: 12)).corner == 12)
        // Without a row the bar begins below the corners.
        #expect(insets(open, flat, top: 82, bottom: 34, beside: UIEdgeInsets(top: 82, left: 90, bottom: 34, right: 90)) == ShellInsets(top: 82, bottom: 34))
    }

    /// The row is inside of what the status takes, or there is none.
    @Test(arguments: [2, 40, 55.6, 56, 60, 110] as [CGFloat]) func aFlatStatusOfAnyHeight(height: CGFloat) throws {
        let all = insets(open, UIEdgeInsets(top: height, left: 0, bottom: 0, right: 0), top: height, bottom: 0,
                         reserved: [CGRect(x: 751, y: 0, width: 200, height: height)])
        #expect((all.row != nil) == (height > 55.5))
        guard let row = all.row else { return }
        #expect(row.top >= 0 && row.top + row.height <= all.top && row.height == 56 && row.right == 200)
    }

    /// Of no device: nothing at the top or very much, one side alone, a strip as wide as none is.
    @Test(arguments: [0, 16, 62, 110] as [CGFloat], [UIEdgeInsets.zero, UIEdgeInsets(top: 0, left: 130, bottom: 0, right: 0), UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 37)])
    func madeUpWindows(top: CGFloat, sides: UIEdgeInsets) {
        for size in [CGSize(width: 320, height: 480), CGSize(width: 700, height: 300), CGSize(width: 1400, height: 500)] {
            var safe = sides
            safe.top = top
            let side = ShellRules.side(size, safe: safe, edge: nil), narrow = size.width < ShellRules.wide
            #expect(side?.width == (narrow && sides != .zero ? sides.left + sides.right : nil))
            let web = ShellRules.webFrame(size, top: top, side: side, shared: false)
            #expect(web.minY == top && web.maxY == size.height)
            #expect(web.minX == (narrow ? sides.left : 0) && web.maxX == size.width - (narrow ? sides.right : 0))
            #expect(insets(size, safe, top: top, bottom: 0) == ShellInsets(top: top, right: sides.right, left: sides.left))
            // The system's bar, where it asks for one: in what is covered at that side, and nowhere else.
            for edge in [ScreenSide.left, .right] {
                let covered = edge == .left ? sides.left : sides.right
                let strip = ShellRules.strip(size, safe: safe, edge: edge)
                #expect(strip?.width == (narrow && covered > 0 ? covered : nil))
                if let strip {
                    let entry = CGRect(x: strip.midX - 10, y: 100, width: 20, height: 40), menu = ShellRules.menuEdge(at: entry, strip: strip)
                    #expect(!menu.intersects(strip) && menu.minX >= 0 && menu.maxX <= size.width && menu.midY == entry.midY)
                }
            }
        }
    }

    /// Measured on an iPad Pro, iPadOS 27.2.1: a small window, one that touches the status, and full screen.
    @Test func theButtonsOfAWindowAreInItsTopRow() {
        func controls(_ under: CGFloat, _ beside: UIEdgeInsets) -> ShellInsets.Controls? {
            ShellRules.controls(under: UIEdgeInsets(top: under, left: 0, bottom: 10, right: 0), beside: beside)
        }
        #expect(controls(53, UIEdgeInsets(top: 10, left: 66, bottom: 10, right: 9)) == .init(top: 10, height: 43, left: 66, right: 0))
        #expect(controls(75, UIEdgeInsets(top: 32, left: 66, bottom: 10, right: 9.5)) == .init(top: 32, height: 43, left: 66, right: 0))
        #expect(controls(32, UIEdgeInsets(top: 32, left: 9, bottom: 20, right: 9)) == nil)
        // The side is old for a moment.
        #expect(controls(32, UIEdgeInsets(top: 32, left: 66, bottom: 20, right: 9)) == nil)
        // From right to left. (Not seen on a device.)
        #expect(controls(53, UIEdgeInsets(top: 10, left: 9, bottom: 10, right: 66)) == .init(top: 10, height: 43, left: 0, right: 66))
    }

    /// `top` stays what is under the buttons, and a page that is laid out below them hears nothing of them.
    @Test func theButtonsComeBesideTheTop() {
        let small = CGSize(width: 375, height: 486), safe = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        let controls = ShellInsets.Controls(top: 10, height: 43, left: 66, right: 0)
        func all(_ shared: Bool) -> ShellInsets {
            ShellRules.insets(shared: shared, size: small, safe: safe, top: 53, bottom: 10, reserved: [], controls: controls)
        }
        #expect(all(true) == ShellInsets(top: 53, bottom: 10, controls: controls))
        #expect(all(false) == ShellInsets(bottom: 10))
        #expect((all(true).payload["controls"] as? [String: CGFloat]) == ["top": 10, "height": 43, "left": 66, "right": 0])
        #expect(all(false).payload["controls"] == nil)
    }

    @Test func onlyAnIPadsWindowHasButtons() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        try await page.share(true)
        shell.systemCorners = { _ in (UIEdgeInsets(top: 53, left: 0, bottom: 10, right: 0), UIEdgeInsets(top: 10, left: 66, bottom: 10, right: 9)) }
        #expect(shell.insets.top == 53)
        shell.traitOverrides.userInterfaceIdiom = .pad
        shell.updateTraitsIfNeeded()
        #expect(shell.insets.controls == .init(top: 10, height: 43, left: 66, right: 0))
        shell.traitOverrides.userInterfaceIdiom = .phone
        shell.updateTraitsIfNeeded()
        #expect(shell.insets.controls == nil)
    }

    @Test func theEventCarriesTheWholeSet() {
        let plain = ShellInsets(bottom: 34).payload
        #expect(Set(plain.keys) == ["top", "right", "bottom", "left"])
        let full = ShellInsets(top: 82, bottom: 34, row: .init(top: 20, height: 56, right: 140), corner: 26).payload
        #expect(full["corner"] as? CGFloat == 26)
        #expect((full["row"] as? [String: CGFloat]) == ["top": 20, "height": 56, "right": 140])
        #expect(ShellInsets(barAtSide: true).payload["bar"] as? String == "side")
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
        // By the system, at the side or for the round corners.
        let covered = web.frame != shell.view.bounds

        try await page.share(true)
        var events = try await page.heard()
        #expect(web.frame == shell.view.bounds)
        #expect(events.count == (covered ? 2 : 1), "one event for the change: \(events)")
        #expect((events.last?["top"] as? Int ?? -1) >= Int(top))
        try await page.share(true)
        #expect(try await page.heard().count == events.count, "nothing changed")

        try await page.share(false)
        events = try await page.heard()
        #expect(web.frame.minY >= top)
        #expect(events.last?["top"] as? Int == 0 && events.last?["row"] == nil)

        try await page.share(true)
        try await page.reload()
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
            try await eventually("the page is as high as its view, \(when.rawValue)") {
                abs((Double(try await page.js("return String(window.innerHeight)") ?? "") ?? -1) - web.frame.height) <= 1
            }
            // Time for WebKit to add an inset of its own, which it must not.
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
        try await page.told()
        #expect(try await page.listen() == "1")
        let start = ContinuousClock.now
        page.window.frame.size.height -= 100
        shell.additionalSafeAreaInsets.left = 5
        page.window.layoutIfNeeded()
        // The second step comes while the shell still waits after the first.
        try await Task.sleep(for: .milliseconds(150))
        shell.additionalSafeAreaInsets.right = 91
        page.window.layoutIfNeeded()
        // A machine that slept past the shell's half second has had the first step told on its own.
        let inTime = ContinuousClock.now < start + .milliseconds(500)
        var count = 2
        switch meanwhile {
        // Not by the page: on a busy machine its call can take longer than the shell waits for the window.
        case "shared again meanwhile": shell.share(true)
        case "given up meanwhile": shell.share(false)
        case "reloaded meanwhile":
            try await page.reload()
            #expect(try await page.listen() == "1")
            count = 1
        default: break
        }
        let events = try await page.heard()
        #expect(events.count == count || !inTime && count == 2 && events.count == 3, "\(events)")
        #expect(events.last.map { $0 as NSDictionary } == shell.insets.payload as NSDictionary)
    }

    /// The system can leave out the edge while the clock and the camera still are at the side: the page never lies under them.
    @Test func withoutAnEdgeThePageKeepsClearOfTheStatusToo() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        page.leaveAStrip(.right)
        shell.systemEdge = { _ in nil }
        shell.view.setNeedsLayout()
        page.window.layoutIfNeeded()
        shell.set(NavBar(visible: true))
        #expect(shell.page.webView.frame.maxX == shell.view.bounds.width - 84)
        #expect(!shell.tabBar.isHidden && shell.systemBar?.layer.isHidden == true, "the bar is where the system has it")
    }

    /// The trait can come before the new size.
    @Test func theEdgeAloneIsNotToldApart() async throws {
        let page = try await FakePage(edge: nil)
        defer { page.close() }
        let shell = page.shell
        shell.additionalSafeAreaInsets.right = 84
        try await page.share(true)
        shell.set(NavBar(visible: true))
        try await page.told()
        #expect(try await page.listen() == "1")
        let start = ContinuousClock.now
        shell.systemEdge = { _ in .right }
        shell.view.setNeedsLayout()
        page.window.layoutIfNeeded()
        // The new size comes while the shell still waits after the edge.
        try await Task.sleep(for: .milliseconds(150))
        shell.additionalSafeAreaInsets.left = 5
        page.window.layoutIfNeeded()
        // A machine that slept past the shell's half second has had the edge told on its own.
        let inTime = ContinuousClock.now < start + .milliseconds(500)
        let system = try #require(shell.systemBar)
        #expect(shell.tabBar.isHidden && !system.layer.isHidden, "the system's bar in place of ours")
        let events = try await page.heard()
        #expect(events.count == 2 || !inTime && events.count == 3, "\(events)")
        shell.systemEdge = { _ in nil }
        shell.view.setNeedsLayout()
        page.window.layoutIfNeeded()
        #expect(system.layer.isHidden && system.isTabBarHidden && !shell.tabBar.isHidden, "and ours in place of the system's")
    }

    /// What the system reserves can change during the wait, with no layout to say so: here the flat status of an open Duo.
    @Test func whatIsReservedLateIsStillTold() async throws {
        let page = try await FakePage(edge: nil)
        defer { page.close() }
        let shell = page.shell
        shell.hasSideBars = true
        var reserved: [CGRect] = []
        shell.systemReserved = { _ in reserved }
        shell.additionalSafeAreaInsets.top = 82
        page.window.layoutIfNeeded()
        try await page.share(true)
        try await page.told()
        #expect(try await page.listen() == "1")
        shell.additionalSafeAreaInsets.left = 5
        page.window.layoutIfNeeded()
        reserved = [CGRect(x: shell.view.bounds.width - 144, y: 0, width: 144, height: 82)]
        let events = try await page.heard()
        #expect(events.count == 2, "\(events)")
        #expect((events.last?["row"] as? [String: Any])?["right"] as? Int == 144)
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

    /// A keyboard can stay docked and still leave the strip, or come to cover it.
    @Test func theBarInTheStripFollowsADockedKeyboard() async throws {
        let page = try await FakePage(edge: .right)
        defer { page.close() }
        let shell = page.shell
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        shell.set(NavBar(visible: true))
        let layer = try #require(shell.systemBar?.layer)
        #expect(!layer.isHidden)
        let screen = page.window.screen
        func keyboard(width: CGFloat) {
            let frame = CGRect(x: 0, y: 400, width: width, height: screen.bounds.height - 400)
            NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: screen,
                                            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: frame,
                                                       UIResponder.keyboardAnimationDurationUserInfoKey: 0.0])
        }
        keyboard(width: screen.bounds.width)
        #expect(layer.isHidden, "covered")
        keyboard(width: 200)
        #expect(!layer.isHidden, "stops short")
        keyboard(width: screen.bounds.width)
        #expect(layer.isHidden, "covered again")
    }

    /// What it covers at the bottom, told to a page that keeps clear of nothing else: our bar, or the line to go home alone.
    @Test func whatEachBarCoversAtTheBottom() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        shell.set(NavBar(visible: true))
        #expect(shell.systemBar == nil, "an ordinary iPhone has none")
        #expect(shell.insets == ShellInsets(bottom: shell.tabBar.bounds.height.rounded()))
        #expect(shell.tabBar.bounds.height > shell.view.safeAreaInsets.bottom)

        shell.systemEdge = { _ in .right }
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        let beside = ShellInsets(bottom: shell.view.safeAreaInsets.bottom.rounded(), barAtSide: true)
        #expect(shell.insets == beside)
        shell.set(NavBar(visible: false))
        #expect(shell.insets == beside, "hidden, the same")
    }

    /// The web says whether its page leaves room for the bar: a document leaves none, a page under a dialog does.
    @Test func aPageWithoutRoomForTheBarReachesTheBottom() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        func bottom() -> CGFloat { shell.insets.bottom }
        let bar = shell.tabBar.bounds.height.rounded(), safe = shell.view.safeAreaInsets.bottom.rounded()
        shell.set(NavBar(visible: true, room: true))
        #expect(bottom() == bar)
        shell.set(NavBar(visible: false, room: true))
        #expect(bottom() == bar, "under a dialog")
        shell.set(NavBar(visible: false, room: false))
        #expect(bottom() == safe, "a document")
        shell.set(NavBar(visible: false))
        #expect(bottom() == bar, "an interface that does not say it")

        shell.documentStarts()
        #expect(bottom() == safe, "nothing said yet")
        shell.set(NavBar(visible: false, room: true))
        #expect(bottom() == bar, "room for a bar that was not shown yet")
    }

    /// From the page's call to the event it hears.
    @Test func thePageHearsWhatItsRoomChanges() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        func say(_ room: Bool) async throws -> CGFloat? {
            _ = try await page.js("await petalbookShell.call('nav.bar', { active: 'home', visible: false, unread: 0, canCreate: true, room: \(room) }); return 'ok'")
            return try await page.heard().last?["bottom"] as? CGFloat
        }
        _ = try await page.listen()
        #expect(try await say(true) == shell.tabBar.bounds.height.rounded())
        #expect(try await say(false) == shell.view.safeAreaInsets.bottom.rounded())
        #expect(try await say(true) == shell.tabBar.bounds.height.rounded())
    }

    /// The system names no edge for a moment while the phone opens or turns.
    @Test func ourBarDoesNotFlashOverADocument() async throws {
        let page = try await FakePage(edge: .right)
        defer { page.close() }
        page.leaveAStrip(.right)
        let shell = page.shell
        shell.set(NavBar(visible: true, room: false))
        #expect(shell.systemBar?.layer.isHidden == false && shell.tabBar.isHidden)
        shell.systemEdge = { _ in nil }
        shell.view.setNeedsLayout()
        page.window.layoutIfNeeded()
        #expect(shell.tabBar.isHidden)
    }

    /// At the side there is nothing to leave room for: what the page keeps clear of beside it stays.
    @Test(arguments: [ScreenSide.left, .right])
    func roomChangesNothingBesideTheBarAtTheSide(_ side: ScreenSide) async throws {
        let page = try await FakePage(edge: side)
        defer { page.close() }
        page.leaveAStrip(side)
        let shell = page.shell
        for shares in [false, true] {
            shell.share(shares)
            shell.set(NavBar(visible: true, room: true))
            page.window.layoutIfNeeded()
            let insets = shell.insets, frame = shell.page.webView.frame
            #expect(insets.barAtSide)
            #expect(shares ? (side == .left ? insets.left : insets.right) == 84 : frame.width <= shell.view.bounds.width - 84)
            shell.set(NavBar(visible: true, room: false))
            page.window.layoutIfNeeded()
            #expect(shell.insets == insets && shell.page.webView.frame == frame)
        }
    }

    @Test func theWebHidesAndShowsTheBarInTheStrip() async throws {
        let page = try await FakePage(edge: .right)
        defer { page.close() }
        let shell = page.shell
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        let system = try #require(shell.systemBar)
        // The page may have asked for it by itself.
        shell.documentStarts()
        #expect(system.layer.isHidden && system.isTabBarHidden, "nobody asked for it yet")
        shell.set(NavBar(visible: true))
        #expect(!system.layer.isHidden && !system.isTabBarHidden && system.layer.alpha == 1)
        shell.set(NavBar(visible: false))
        #expect(system.layer.isHidden && system.isTabBarHidden && shell.tabBar.isHidden, "it goes at once")
        shell.set(NavBar(visible: true))
        // Time for what was left of the hiding to come: it must not take the bar away again.
        try await Task.sleep(for: .seconds(1))
        #expect(!system.layer.isHidden && !system.isTabBarHidden && system.layer.alpha == 1 && shell.tabBar.isHidden)
        shell.documentStarts()
        #expect(system.layer.isHidden, "a new document")
    }

    /// It never starts again, and never moves from one view to another.
    @Test func thePageStaysWhereItIsWhateverTheBarDoes() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell, web = shell.page.webView
        _ = try await page.js("window.same = 'same'; return ''")
        func check(_ when: Comment) {
            #expect(shell.page.webView === web && web.superview === shell.view && shell.view.subviews.first { !($0 is TopTap) } === web, when)
        }
        shell.set(NavBar(visible: true))
        check("bar at the bottom")
        shell.systemEdge = { _ in .right }
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        check("closed")
        let system = try #require(shell.systemBar)
        for index in system.viewControllers!.indices {
            press(system, index)
            check("pressed \(index)")
        }
        shell.set(NavBar(visible: false))
        check("hidden")
        shell.systemEdge = { _ in .left }
        shell.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 84, bottom: 0, right: 0)
        page.window.layoutIfNeeded()
        check("turned")
        shell.systemEdge = { _ in nil }
        shell.additionalSafeAreaInsets = .zero
        page.window.layoutIfNeeded()
        check("open")
        #expect(try await page.js("return window.same ?? 'started again'") == "same")
    }

    /// What is pressed beside the strip is meant for the page, also where the system's bar is wider than the strip.
    @Test(arguments: [ScreenSide.left, .right]) func thePageIsPressedBesideTheStrip(_ side: ScreenSide) async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        page.leaveAStrip(side)
        shell.set(NavBar(visible: true))
        let system = try #require(shell.systemBar)
        let size = shell.view.bounds.size
        // A stand-in for such a bar: not every simulator has one.
        let wide = UIView(frame: CGRect(x: side == .left ? 0 : size.width - 132, y: 0, width: 132, height: size.height))
        system.view.addSubview(wide)
        func hit(_ x: CGFloat, _ y: CGFloat) -> UIView? {
            shell.view.hitTest(CGPoint(x: side == .left ? x : size.width - x, y: y), with: nil)
        }
        for y in [150, 300, 450, 600] as [CGFloat] {
            for x in [90, 110, 130, 200] as [CGFloat] {
                #expect(hit(x, y)?.isDescendant(of: shell.page.webView) == true, "\(x), \(y)")
            }
            #expect(hit(42, y) === wide, "in the strip, the bar: \(y)")
        }
    }

    @Test func anEntryInTheStripIsPressed() async throws {
        let page = try await FakePage()
        defer { page.close() }
        let shell = page.shell
        page.leaveAStrip(.right)
        shell.set(NavBar(visible: true))
        page.window.layoutIfNeeded()
        let system = try #require(shell.systemBar)
        let strip = system.layer.strip
        // Elsewhere than on a closed iPhone Duo the system's bar is at the bottom: only its end is in the strip,
        // and on an iPad there is room between its entries.
        let stands = system.tabBar.bounds.height > system.tabBar.bounds.width
        func entries() -> Set<UIView> {
            var found: Set<UIView> = []
            for y in stride(from: 5, to: strip.maxY, by: 10) {
                for x in stride(from: strip.minX + 5, to: strip.maxX, by: 10) {
                    guard let hit = shell.view.hitTest(CGPoint(x: x, y: y), with: nil), hit.isDescendant(of: system.layer) else { continue }
                    if stands { #expect(hit is UIControl, "\(x), \(y): \(hit)") }
                    found.insert(hit)
                }
            }
            return found
        }
        #expect(stands ? entries().count == 5 : !entries().isEmpty)
        shell.set(NavBar(visible: false))
        #expect(entries().isEmpty, "a hidden bar")
    }

    @Test func ofMoreThanFiveEntriesTheStripHasTheFirstFive() throws {
        let items = items() + items()
        var pressed: [UITabBarItem] = []
        let system = SystemBar { pressed.append($0) }
        system.show(items, selected: items[4])
        let tabs = try #require(system.viewControllers)
        #expect(tabs.count == 5 && system.selectedIndex == 4)
        press(system, 0)
        #expect(pressed == [items[0]])
        // It has no entry there, so nothing moves.
        system.show(items, selected: items[5])
        #expect(system.viewControllers == tabs && system.selectedIndex == 4)
        // Another language: the same entries with other names.
        items[0].accessibilityLabel = "Anfang"
        system.show(items, selected: items[0])
        #expect(system.viewControllers?.first?.tabBarItem.title == "Anfang")
        #expect(system.viewControllers == tabs)
    }

    /// As the system does it: it asks first.
    private func press(_ system: SystemBar, _ index: Int) {
        if system.tabBarController(system, shouldSelect: system.viewControllers![index]) { system.selectedIndex = index }
    }

    @Test func aPressInTheStripIsToldAndNewLeavesTheSelection() async throws {
        let page = try await FakePage(edge: .right)
        defer { page.close() }
        let shell = page.shell
        shell.additionalSafeAreaInsets.right = 84
        page.window.layoutIfNeeded()
        _ = try await page.js("window.pressed = []; petalbookShell.on('nav.select', (p) => window.pressed.push(p.id)); return ''")
        let system = try #require(shell.systemBar)
        shell.set(NavBar(active: "me", visible: true, canCreate: true))
        #expect(system.selectedIndex == 4)
        press(system, 2)
        #expect(system.selectedIndex == 4 && shell.tabBar.selectedItem?.tag == 4, "New is no place")
        shell.set(NavBar(active: "me", visible: true, canCreate: false))
        press(system, 2)
        #expect(system.selectedIndex == 4, "dimmed, and still pressed")
        press(system, 3)
        #expect(system.selectedIndex == 3 && shell.tabBar.selectedItem?.tag == 3)
        // Before the web has answered: back to where it said it was.
        press(system, 2)
        #expect(system.selectedIndex == 4 && shell.tabBar.selectedItem?.tag == 4)
        #expect(try await page.js("return window.pressed.join()") == "new,new,notifications,new")
        // The web's word, not a press.
        shell.set(NavBar(active: "home", visible: true))
        #expect(system.selectedIndex == 0)
    }

    private func items() -> [UITabBarItem] {
        ["Home", "Search", "New"].map { UITabBarItem(title: $0, image: UIImage(systemName: "house"), selectedImage: UIImage(systemName: "house.fill")) }
    }

    @Test func theSystemsBarShowsTheItemsAndPassesAPressOn() {
        let items = items()
        var pressed: [UITabBarItem] = []
        let system = SystemBar { pressed.append($0) }
        system.show(items, selected: items[0])
        #expect(system.viewControllers?.map { $0.tabBarItem.title } == ["Home", "Search", "New"])
        press(system, 1)
        #expect(pressed == [items[1]])
        #expect(system.selectedIndex == 0, "nobody said that it is selected")
    }

    @Test func theSystemsBarShowsWhatIsSelectedUnreadAndDimmed() throws {
        let items = items()
        var pressed: [UITabBarItem] = []
        let system = SystemBar { pressed.append($0) }
        let dimmed = UIImage(systemName: "plus")?.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)
        items[1].badgeValue = "99+"
        items[2].image = dimmed
        items[2].accessibilityValue = "Unavailable"
        system.show(items, selected: items[0])
        let tabs = try #require(system.viewControllers)
        try #require(tabs.count == 3)
        #expect(system.selectedIndex == 0)
        #expect(tabs.map { $0.tabBarItem.badgeValue } == [nil, "99+", nil])
        #expect(tabs[0].tabBarItem.selectedImage == items[0].selectedImage)
        #expect(tabs[2].tabBarItem.image == dimmed && tabs[2].tabBarItem.isEnabled)
        #expect(tabs[2].tabBarItem.accessibilityValue == "Unavailable")
        press(system, 2)
        #expect(pressed == [items[2]], "dimmed, and still pressed")
        items[1].badgeValue = nil
        system.show(items, selected: items[1])
        #expect(system.viewControllers == tabs, "the same tabs")
        #expect(system.selectedIndex == 1 && tabs[1].tabBarItem.badgeValue == nil)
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
        leaveTheStatusBarAlone()
        window.rootViewController = shell
        window.frame = CGRect(x: 0, y: 0, width: min(scene.screen.bounds.width, 500), height: scene.screen.bounds.height)
        window.isHidden = false
        try await loaded()
    }

    /// A web that would ask for the whole window does not see that it can: here only the tests ask.
    private func leaveTheStatusBarAlone() {
        let content = shell.page.webView.configuration.userContentController
        // A copy: WebKit's own list grows with each one added, and going through it would never end.
        let scripts = content.userScripts.map(\.self)
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: """
            const define = Object.defineProperty
            Object.defineProperty = (on, name, as) => {
                if (name !== 'petalbookShell') return define(on, name, as)
                Object.defineProperty = define
                const calls = as.value.calls.filter((call) => call !== 'statusbar.share')
                return define(on, name, { value: Object.freeze({ ...as.value, calls }) })
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        scripts.forEach(content.addUserScript)
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// As a closed iPhone Duo does, which may have one there already.
    func leaveAStrip(_ side: ScreenSide) {
        let safe = shell.view.safeAreaInsets
        shell.systemEdge = { _ in side }
        if side == .left { shell.additionalSafeAreaInsets.left = max(0, 84 - safe.left) }
        if side == .right { shell.additionalSafeAreaInsets.right = max(0, 84 - safe.right) }
        shell.view.setNeedsLayout()
        window.layoutIfNeeded()
    }

    func loaded() async throws {
        // The web says it once for each document, when it has drawn what it starts with and asked for its bar, if it has one.
        try await eventually("the page has something to show") { shell.pageIsShown }
        try await pageLoaded(shell.page.webView)
        // It takes the presses until it is gone.
        shell.opening?.shown()
        try await eventually("the opening is gone") { shell.opening == nil }
    }

    /// What the document before has said does not count for the new one.
    func reload() async throws {
        shell.page.webView.reload()
        shell.pageIsShown = false
        try await loaded()
    }

    /// Returns once the page has heard what the shell keeps clear now, also where the shell first waits for the window.
    func told() async throws {
        try await eventually("the page has heard what to keep clear") {
            let last = try await js("let last = null; petalbookShell.on('insets', (i) => last = i)(); return JSON.stringify(last)")
            let heard = try JSONSerialization.jsonObject(with: Data((last ?? "null").utf8), options: .fragmentsAllowed) as? NSDictionary
            return heard == shell.insets.payload as NSDictionary
        }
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
        try await told()
        // Time for one more that must not come. What was sent already comes before the answer to the next script.
        try await Task.sleep(for: .seconds(1))
        let text = try #require(try await js("return JSON.stringify(window.heard)"))
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
    }
}
