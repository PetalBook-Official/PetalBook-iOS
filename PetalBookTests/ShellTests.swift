import Foundation
import Testing
import UIKit
import WebKit
@testable import PetalBook

@MainActor struct ShellTests {
    @Test(arguments: [(true, 767, false, true), (true, 768, false, false), (true, 400, true, false), (false, 400, false, false)])
    func bar(_ visible: Bool, _ width: CGFloat, _ keyboard: Bool, _ shown: Bool) {
        #expect(ShellRules.showsBar(NavBar(visible: visible), width: width, keyboard: keyboard) == shown)
    }

    @Test func aDocumentHasTheBarOnlyAtTheSide() {
        let document = NavBar(visible: true, room: false)
        #expect(ShellRules.showsBar(document, width: 466, keyboard: false, atSide: true))
        #expect(!ShellRules.showsBar(document, width: 466, keyboard: false, atSide: false))
        #expect(ShellRules.showsBar(NavBar(visible: true, room: true), width: 466, keyboard: false, atSide: false))
    }

    @Test func whatTheShellCoversAtTheBottom() {
        func inset(_ width: CGFloat, keyboard: Bool = false, room: Bool = true) -> CGFloat {
            ShellRules.bottomInset(width: width, bar: 83, safe: 34, keyboard: keyboard, room: room)
        }
        #expect(inset(400) == 83)
        #expect(inset(400, room: false) == 34)
        #expect(inset(400, keyboard: true) == 0)
        #expect(inset(768) == 34)
    }

    @Test(arguments: [(CGRect(x: 0, y: 500, width: 400, height: 300), true), (CGRect(x: 0, y: 740, width: 400, height: 60), false),
                      (CGRect(x: 40, y: 300, width: 320, height: 260), false), (CGRect(x: 0, y: 800, width: 400, height: 300), false),
                      (CGRect.zero, false)])
    func dockedKeyboard(_ keyboard: CGRect, _ docked: Bool) {
        #expect(ShellRules.isDocked(keyboard, in: CGRect(x: 0, y: 0, width: 400, height: 800)) == docked)
    }

    /// A keyboard that went is under the screen it was on, which can be the middle of the screen once that is turned.
    @Test func aHiddenKeyboardIsForgotten() {
        let screen = CGRect(x: 0, y: 0, width: 1210, height: 834)
        let shown = CGRect(x: 0, y: 406, width: 1210, height: 428), hidden = shown.offsetBy(dx: 0, dy: 428)
        #expect(ShellRules.kept(shown, on: screen) == shown)
        #expect(!ShellRules.isDocked(ShellRules.kept(hidden, on: screen), in: CGRect(x: 0, y: 0, width: 834, height: 1210)))
    }

    @Test(arguments: [(CGSize(width: 402, height: 874), true), (CGSize(width: 874, height: 402), false), (CGSize(width: 500, height: 402), false)])
    func aTurnIsNotAChangeOfWidth(new: CGSize, turned: Bool) {
        #expect(ShellRules.turns(CGSize(width: 874, height: 402), to: new) == turned)
    }

    @Test func theOldLayoutLiesOverThePageUntilTheNewOneIsDrawn() async throws {
        let shell = Shell.make()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<1200 where shell.page.webView.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        #expect(window.backgroundColor == shell.view.backgroundColor)
        // Long, so that it is the page that is waited for.
        shell.pictureLimit = .seconds(60)
        let turn = Turn(), size = shell.view.bounds.size, turned = CGSize(width: size.height, height: size.width)
        shell.viewWillTransition(to: CGSize(width: size.width / 2, height: size.height), with: turn)
        #expect(shell.picture == nil, "made narrower, not turned")
        shell.viewWillTransition(to: turned, with: turn)
        let picture = try #require(shell.picture)
        let order = shell.view.subviews
        #expect(try #require(order.firstIndex(of: picture)) == #require(order.firstIndex(of: shell.page.webView)) + 1)
        #expect(!picture.isUserInteractionEnabled)
        turn.begin()
        for _ in 0..<200 where shell.picture != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shell.picture == nil && picture.superview == nil)

        // The system does not say that it turns, and then the app leaves the screen.
        shell.pictureLimit = .milliseconds(100)
        shell.viewWillTransition(to: turned, with: Turn())
        #expect(shell.picture != nil)
        for _ in 0..<100 where shell.picture != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shell.picture == nil)
        shell.pictureLimit = .seconds(60)
        shell.viewWillTransition(to: turned, with: Turn())
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(shell.picture == nil)
    }

    @Test func backKeepsAFailureWithNothingBehindIt() {
        let page = Shell.make().page
        page.webView(page.webView, didFail: nil, withError: URLError(.cannotConnectToHost))
        #expect(page.failed)
        page.back()
        #expect(page.failed)
    }

    /// The one before must not live on, nor speak for the new one.
    @Test func aPageThatStartsOverHasAWebViewOfItsOwn() async throws {
        let shell = Shell.make()
        shell.loadViewIfNeeded()
        shell.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        shell.view.layoutIfNeeded()
        shell.set(NavBar(active: "me", visible: true))
        weak let old = shell.page.webView
        var ready = 0
        shell.bridge.ready = { ready += 1 }
        for _ in 0..<1200 where shell.page.webView.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        func say(_ web: WKWebView) async throws -> String? {
            try await web.callAsyncJavaScript("try { await petalbookShell.call('app.ready'); return 'heard' } catch (e) { return e.code }", contentWorld: .page) as? String
        }
        #expect(try await say(shell.page.webView) == "heard")
        // It went to another page of its own: a way back that must not be left.
        _ = try await shell.page.webView.callAsyncJavaScript("history.pushState(null, '', '/moved')", contentWorld: .page)
        for _ in 0..<1200 where !shell.page.webView.canGoBack { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shell.page.webView.canGoBack)
        do {
            let before = shell.page.webView
            shell.page.startOver(at: AppScheme.start)
            #expect(try await say(before) == "denied")
            #expect(ready == 1)
        }
        let new = shell.page.webView
        shell.view.layoutIfNeeded()
        #expect(new !== old && new.superview === shell.view && new.frame.width == 400 && !new.canGoBack)
        #expect(shell.view.subviews.suffix(2).elementsEqual([shell.tabBar, shell.opening], by: ===) && shell.tabBar.isHidden)
        for _ in 0..<1200 where new.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await say(new) == "heard")
        // Its colors are followed, not those of the one before: as for an interface that does not say them itself.
        for _ in 0..<1200 where !shell.hasColors { try await Task.sleep(for: .milliseconds(50)) }
        shell.forgetColors()
        for _ in 0..<1200 where shell.followsColor { try await Task.sleep(for: .milliseconds(50)) }
        let reads = shell.colorReads
        _ = try await new.callAsyncJavaScript("""
            document.querySelectorAll('meta[name=theme-color]').forEach((m) => m.remove())
            document.head.append(Object.assign(document.createElement('meta'), { name: 'theme-color', content: '#fdf6e3' }))
            """, contentWorld: .page)
        for _ in 0..<1200 where shell.colorReads == reads { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shell.colorReads > reads)
        for _ in 0..<1200 where old != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(old == nil)
    }

    /// The page's color is read for a moment after a change, not all the time: an open app that does nothing must rest.
    @Test func aStillPageIsNotRead() async throws {
        let shell = Shell.make()
        // On the screen: a page that is not drawn has no new colors.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<1200 where shell.page.webView.isLoading || shell.followsColor { try await Task.sleep(for: .milliseconds(50)) }
        try #require(!shell.followsColor && shell.colorReads > 0)
        // From here as an interface that does not say its colors: one that does is not read at all.
        for _ in 0..<1200 where !shell.hasColors { try await Task.sleep(for: .milliseconds(50)) }
        shell.forgetColors()
        let reads = shell.colorReads
        try await Task.sleep(for: .seconds(5))
        #expect(shell.colorReads == reads)
        // A change of the look, and of nothing else.
        shell.overrideUserInterfaceStyle = shell.traitCollection.userInterfaceStyle == .dark ? .light : .dark
        for _ in 0..<1200 where shell.colorReads == reads { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shell.colorReads > reads)
        for _ in 0..<1200 where shell.followsColor { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!shell.followsColor)
        // The web alone says so with `theme-color`.
        let before = shell.colorReads
        _ = try await shell.page.webView.callAsyncJavaScript("""
            document.querySelectorAll('meta[name=theme-color]').forEach((m) => m.remove())
            document.head.append(Object.assign(document.createElement('meta'), { name: 'theme-color', content: '#fdf6e3' }))
            """, contentWorld: .page)
        for _ in 0..<1200 where shell.colorReads == before { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shell.colorReads > before)
    }

    @Test func theEntriesAreCores() {
        #expect(NavEntry.all.map(\.id) == ["home", "search", "new", "notifications", "me"])
        for entry in NavEntry.all { #expect(UIImage(systemName: entry.icon.ios) != nil && !entry.title.isEmpty) }
    }

    @Test func onlyTheInterfaceInTheAppMayCall() {
        #expect(ShellBridge.mayCall(isMainFrame: true, scheme: "petalbook", host: "app"))
        #expect(!ShellBridge.mayCall(isMainFrame: false, scheme: "petalbook", host: "app"))
        #expect(!ShellBridge.mayCall(isMainFrame: true, scheme: "https", host: "app"))
        #expect(!ShellBridge.mayCall(isMainFrame: true, scheme: "petalbook", host: "elsewhere"))
    }

    @Test func theBridgeRefusesWhatIsNotAllowed() throws {
        let bridge = ShellBridge()
        let bar: [String: Any] = ["active": "me", "visible": true, "unread": 3, "canCreate": true]
        func but(_ key: String, _ value: Any) -> [String: Any] { bar.merging([key: value]) { $1 } }
        let refused: [(String, [String: Any])] = [
            ("nav.bar", [:]), ("nav.bar", but("active", "elsewhere")), ("nav.bar", but("visible", 1)),
            ("nav.bar", but("unread", -1)), ("nav.bar", but("unread", NSNumber(value: true))), ("nav.bar", but("unread", 1.5)), ("nav.bar", but("room", 1)), ("nav.bar", but("room", "no")), ("nav.bar", but("room", NSNull())), ("theme.set", ["mode": "blue"]),
            ("link.openExternal", ["url": "file:///etc/hosts"]), ("link.openExternal", [:]),
            ("nav.layers", [:]), ("nav.layers", ["open": 1]), ("nav.layers", ["open": "yes"]), ("nav.layers", ["open": NSNull()]),
        ]
        let shell = Shell.make()
        bridge.shell = shell
        for (name, payload) in refused {
            #expect(throws: ShellBridge.Refusal.denied, "\(name) \(payload)") { try bridge.answer(name, payload) }
        }
        #expect(throws: ShellBridge.Refusal.unsupported) { try bridge.answer("files.read", [:]) }
        shell.loadViewIfNeeded()
        _ = try bridge.answer("nav.bar", bar)
        #expect(shell.tabBar.selectedItem?.tag == 4)
        #expect(shell.tabBar.items?[3].badgeValue == "3")
    }

    @Test func theBarShowsWhatTheWebSays() async throws {
        let shell = Shell.make()
        // Not the real page: it would say its own.
        shell.page.webView.loadHTMLString("", baseURL: nil)
        shell.loadViewIfNeeded()
        shell.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        shell.view.layoutIfNeeded()
        #expect(shell.tabBar.isHidden)
        shell.set(NavBar(active: "me", visible: true, unread: 120, canCreate: false))
        #expect(!shell.tabBar.isHidden)
        #expect(shell.tabBar.selectedItem?.tag == 4)
        let items = try #require(shell.tabBar.items)
        #expect(items[3].badgeValue == "99+")
        #expect(items[2].accessibilityValue != nil && items[2].isEnabled)
        // An action is not a place: the selection stays.
        shell.tabBar.selectedItem = items[1]
        shell.tabBar(shell.tabBar, didSelect: items[1])
        #expect(shell.tabBar.selectedItem === items[4])

        // A slow page is not one that stays where it is.
        shell.tabBar.selectedItem = items[0]
        shell.tabBar(shell.tabBar, didSelect: items[0])
        try await Task.sleep(for: .seconds(2))
        #expect(shell.tabBar.selectedItem === items[0], "went back before the page could answer")
        shell.set(NavBar(active: "me", visible: true, unread: 121, canCreate: false))
        #expect(shell.tabBar.selectedItem === items[0], "went back because the count changed")
        for _ in 0..<1200 where shell.tabBar.selectedItem !== items[4] { try await Task.sleep(for: .milliseconds(100)) }
        #expect(shell.tabBar.selectedItem === items[4], "kept an entry the web did not go to")

        shell.view.frame.size.width = 800
        shell.view.layoutIfNeeded()
        #expect(shell.tabBar.isHidden, "the web's sidebar is the navigation of a wide window")
        shell.view.frame.size.width = 400
        shell.view.layoutIfNeeded()
        #expect(!shell.tabBar.isHidden)
        shell.documentStarts()
        #expect(shell.tabBar.isHidden)
    }

    /// The bar beside the search: it was seen to slide away and back with every keyboard.
    @Test func theBarHoldsStillUnderTheKeyboard() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let shell = Shell.make()
        shell.page.webView.loadHTMLString("", baseURL: nil)
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try #require(shell.view.bounds.width < ShellRules.wide && !shell.hasSideBars)
        shell.set(NavBar(active: "search", visible: true))
        // Other tests post keyboards of their own meanwhile.
        NotificationCenter.default.removeObserver(shell)
        let bar = shell.tabBar, screen = window.screen.bounds
        func keyboard(_ height: CGFloat) {
            // As the system does it: within the keyboard's animation.
            UIView.animate(withDuration: 0.2) {
                shell.keyboardMoves(Notification(name: UIResponder.keyboardWillChangeFrameNotification, userInfo: [
                    UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: screen.height - height, width: screen.width, height: 330),
                    UIResponder.keyboardAnimationDurationUserInfoKey: 0.2]))
            }
        }
        func fades() -> Bool { bar.layer.animationKeys()?.contains { $0.hasPrefix("opacity") } == true }
        for _ in 0..<2 {
            keyboard(330)
            #expect(!bar.isHidden && bar.transform == .identity && bar.alpha == 1, "it goes before it is covered")
            for _ in 0..<100 where bar.alpha != 0 { try await Task.sleep(for: .milliseconds(50)) }
            #expect(bar.alpha == 0, "it shines through the keyboard")
            await #expect(throws: ChoiceMenu.Failure.self) { try await shell.choose([], at: "new") }
            keyboard(0)
            #expect(!bar.isHidden && bar.transform == .identity && bar.alpha == 1 && !fades(), "it is not back before the keyboard goes")
        }
        // Gone again before it had covered the bar.
        keyboard(330)
        keyboard(0)
        try await Task.sleep(for: .milliseconds(500))
        #expect(bar.alpha == 1)
        // The strip of a keyboard on the desk leaves a piece of the bar.
        keyboard(60)
        #expect(bar.transform != .identity)
        keyboard(0)
        #expect(bar.transform == .identity)
    }

    @Test(arguments: [(CGRect(x: 0, y: 740, width: 400, height: 60), ShellRules.Cover.part), (CGRect(x: 0, y: 500, width: 400, height: 300), .whole),
                      (CGRect(x: 0, y: 710, width: 400, height: 90), .whole), (CGRect(x: 40, y: 300, width: 320, height: 260), .none),
                      (CGRect(x: 420, y: 600, width: 320, height: 260), .none), (CGRect(x: 0, y: 800, width: 400, height: 300), .none), (CGRect.zero, .none)])
    func whatAKeyboardCoversOfTheBar(_ keyboard: CGRect, _ cover: ShellRules.Cover) {
        #expect(ShellRules.cover(keyboard, over: CGRect(x: 0, y: 717, width: 400, height: 83)) == cover)
    }

    /// Beside a long title the system made the others narrower, and New was not in the middle.
    @Test(arguments: [320, 375, 402, 440, 600] as [CGFloat], [["Home", "Search", "New", "Activity", "Me"], ["Home", "Search", "New", "Notifications", "Me"], ["首页", "搜索", "新建", "通知", "我"]])
    func theEntriesAreEvenlyApart(_ width: CGFloat, _ titles: [String]) async throws {
        guard #available(iOS 26, *) else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        let bar = UITabBar()
        bar.traitOverrides.horizontalSizeClass = .compact
        bar.itemPositioning = .fill
        bar.items = ShellRules.evenTitles(titles, in: width).enumerated().map { index, title in
            let item = UITabBarItem(title: title.text, image: UIImage(systemName: "house"), tag: index)
            if title.size != 10 {
                for state in [UIControl.State.normal, .selected] {
                    item.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: title.size, weight: .semibold)], for: state)
                }
            }
            return item
        }
        window.rootViewController?.view.addSubview(bar)
        bar.frame = CGRect(x: 0, y: 200, width: width, height: 83)
        bar.layoutIfNeeded()
        let middles = try #require(bar.items).map { try #require($0.frame(in: bar)).midX }
        #expect(abs(middles[2] - width / 2) < 1, "\(middles)")
        let gaps = zip(middles.dropFirst(), middles).map { $0 - $1 }
        #expect(gaps.max()! - gaps.min()! < 1, "\(gaps)")
        func labels(_ view: UIView) -> [UILabel] { [view as? UILabel].compactMap(\.self) + view.subviews.flatMap(labels) }
        // The capsule of an entry (its frame) stays clear of the words beside it.
        let frames = try #require(bar.items).map { $0.frame(in: bar)! }
        let words = zip(titles, ShellRules.evenTitles(titles, in: width)).map { name, title in
            (name as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: title.size, weight: .semibold)]).width
        }
        for index in frames.indices.dropLast() {
            #expect(frames[index + 1].minX > frames[index].midX + words[index] / 2, "\(titles[index + 1]) over \(titles[index]): \(frames) \(words)")
            #expect(frames[index].maxX < frames[index + 1].midX - words[index + 1] / 2, "\(titles[index]) over \(titles[index + 1]): \(frames) \(words)")
        }
        for label in labels(bar) { #expect(label.bounds.width > label.intrinsicContentSize.width - 1.5, "cut: \(label.text ?? "") \(label.bounds.width)") }
    }

    @Test func theTitleIsReadWithoutItsSpaces() throws {
        let shell = Shell.make()
        shell.loadViewIfNeeded()
        #expect(try #require(shell.tabBar.items).map(\.accessibilityLabel) == NavEntry.all.map(\.title))
        let even = ShellRules.evenTitles(["Me", "Activity"], in: 440)
        #expect(even[1] == .init(text: "Activity") && even[0].text.trimmingCharacters(in: .whitespaces) == "Me" && even[0].text.count > 10)
        #expect(ShellRules.evenTitles(["Home", "Search", "New", "Notifications", "Me"], in: 320)[3].size < 8)
    }

    @Test func theInterfaceCanTellATestBuild() throws {
        let info = try #require(try ShellBridge().answer("shell.info", [:]) as? [String: Any])
        #if DEBUG
        #expect(info["channel"] as? String == "development")
        #elseif TEST_BUILD
        #expect(info["channel"] as? String == "test")
        #expect(Origin.current == Origin(BuiltOrigin.server))
        #else
        #expect(info["channel"] as? String == "release")
        #endif
        #expect((info["build"] as? String)?.isEmpty == false)
    }

    /// Past half the width, where the speed counts for 0.3 s of travel.
    @Test(arguments: [(60.0, 600.0, true), (210, 0, true), (100, 50, false), (210, -400, false), (0, 900, false), (-20, 900, false)])
    func aSwipeGoesBack(_ travel: CGFloat, _ speed: CGFloat, _ goes: Bool) {
        #expect(ShellRules.goesBack(travel: travel, speed: speed, width: 390) == goes)
    }

    @Test func theEdgeFollowsTheReadingDirection() {
        #expect(ShellRules.backEdge(.leftToRight) == .left)
        #expect(ShellRules.backEdge(.rightToLeft) == .right)
    }

    /// The web compares it with its `Date.now()`: when the finger came down, not when the swipe ended.
    @Test func aSwipeSaysWhenItsTouchBegan() {
        #expect(BackSwipe.time(ofTouch: 100, uptime: 102.5, now: Date(timeIntervalSince1970: 1000.0009)) == 997_500)
    }

    /// The page's own swipes are edge recognizers of the web view. The property stays on: WebKit takes pictures of the
    /// pages left only then.
    private func pageSwipes(_ shell: ShellController) -> [UIGestureRecognizer] {
        (shell.page.webView.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }
    }

    @Test func whileALayerIsOpenOnlyOurSwipeIsOn() throws {
        let shell = Shell.make()
        // Not the real page: it would say its own.
        shell.page.webView.loadHTMLString("", baseURL: nil)
        shell.loadViewIfNeeded()
        // Not all of them: WebKit keeps some of its own off, which must stay so.
        let asMade = pageSwipes(shell).map(\.isEnabled)
        #expect(asMade.contains(true), "WebKit's swipes are not to be found")
        func expect(open: Bool, _ why: Comment) {
            #expect(shell.page.webView.allowsBackForwardNavigationGestures, why)
            #expect(pageSwipes(shell).map(\.isEnabled) == (open ? asMade.map { _ in false } : asMade), why)
            #expect(shell.swipe.isEnabled == open, why)
        }
        func say(_ open: Bool) throws { _ = try shell.bridge.answer("nav.layers", ["open": open]) }
        expect(open: false, "never told")
        #expect(shell.swipe.view === shell.view, "not of one web view")
        try say(true)
        expect(open: true, "a layer is open")
        try say(true)
        try say(false)
        expect(open: false, "all closed")
        try say(true)
        shell.documentStarts()
        expect(open: false, "a new document")
        try say(true)
        shell.page.ended()
        expect(open: false, "the process ended")
        try say(true)
        shell.page.startOver(at: AppScheme.start)
        expect(open: false, "a new web view")
        try say(true)
        expect(open: true, "a layer in the new web view")
    }

    /// Should WebKit's recognizers be of another kind one day: rather a blank picture than two swipes at once.
    @Test func withoutItsRecognizersTheWholeSwipeIsOff() throws {
        let shell = Shell.make()
        shell.page.webView.loadHTMLString("", baseURL: nil)
        shell.loadViewIfNeeded()
        pageSwipes(shell).forEach { shell.page.webView.removeGestureRecognizer($0) }
        _ = try shell.bridge.answer("nav.layers", ["open": true])
        #expect(!shell.page.webView.allowsBackForwardNavigationGestures)
        _ = try shell.bridge.answer("nav.layers", ["open": false])
        #expect(shell.page.webView.allowsBackForwardNavigationGestures)
    }

    /// A page that keeps a drag for itself says so through a recognizer of WebKit's that is of no public kind.
    @Test func aPageThatKeepsADragDoesNotEndTheSwipe() {
        let swipe = BackSwipe()
        #expect(!swipe.canBePrevented(by: UIGestureRecognizer()))
        #expect(swipe.canBePrevented(by: UILongPressGestureRecognizer()))
        #expect(swipe.canBePrevented(by: UIPanGestureRecognizer()))
    }

    /// As WebKit's own swipe: a finger that rested may select or begin a drag, and then the swipe is not one too.
    @Test func onlyATapGoesAlongWithOurSwipe() {
        let swipe = BackSwipe()
        func along(_ other: UIGestureRecognizer) -> Bool { swipe.gestureRecognizer(swipe, shouldRecognizeSimultaneouslyWith: other) }
        #expect(along(UITapGestureRecognizer()))
        #expect(!along(UILongPressGestureRecognizer()))
        #expect(!along(UIPanGestureRecognizer()))
    }

    @Test func thePageHearsNavBack() async throws {
        let shell = Shell.make()
        shell.loadViewIfNeeded()
        shell.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let web = shell.page.webView
        for _ in 0..<1200 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(1))
        _ = try await web.callAsyncJavaScript("""
            window.backs = []
            petalbookShell.on('nav.back', (p) => window.backs.push(`${p.n} ${p.began}`))
            """, contentWorld: .page)
        _ = try shell.bridge.answer("nav.layers", ["open": true])
        shell.swiped(travel: 60, speed: 0, began: 1)
        shell.swiped(travel: 300, speed: 0, began: 1_790_000_000_000)
        // VoiceOver's scrub has no touch of the page's to compare with.
        #expect(shell.accessibilityPerformEscape())
        // A new document has a count of its own, the app goes on with its.
        _ = try shell.bridge.answer("document.starts", [:])
        _ = try shell.bridge.answer("nav.layers", ["open": true])
        shell.swiped(travel: 300, speed: 0, began: 1_790_000_000_001)
        let heard = try await web.callAsyncJavaScript("return window.backs.join('|')", contentWorld: .page) as? String
        #expect(heard == "1 1790000000000|2 undefined|3 1790000000001")
    }

    @Test func thePageSeesTheBridge() async throws {
        let shell = Shell.make()
        shell.loadViewIfNeeded()
        let web = shell.page.webView
        for _ in 0..<1200 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
        let answer = try await web.callAsyncJavaScript("""
            const s = window.petalbookShell
            const code = await s.call('files.read').catch((e) => e.code)
            const inset = await new Promise((done) => s.on('insets', done))
            window.pressed = []
            window.stop = s.on('nav.select', (p) => window.pressed.push(p.id))
            return [s.platform, (await s.call('shell.info')).os, code, typeof inset.bottom].join()
            """, contentWorld: .page) as? String
        #expect(answer == "ios,ios,unsupported,number")
        let items = try #require(shell.tabBar.items)
        shell.tabBar(shell.tabBar, didSelect: items[3])
        _ = try await web.callAsyncJavaScript("window.stop()", contentWorld: .page)
        shell.tabBar(shell.tabBar, didSelect: items[4])
        #expect(try await web.callAsyncJavaScript("return window.pressed.join()", contentWorld: .page) as? String == "notifications")
    }

    /// The web view starts under the status bar, or beside a strip: only what is covered of it counts.
    @Test func theKeyboardCountsAsFarAsItCoversThePage() {
        let view = CGRect(x: 0, y: 0, width: 400, height: 800)
        func height(_ keyboard: CGRect, web: CGRect? = nil) -> CGFloat {
            KeyboardMove(keyboard, over: web ?? view, in: view, duration: 0.25, curve: 7, began: .now).height
        }
        let docked = CGRect(x: 0, y: 500, width: 400, height: 300)
        #expect(height(docked) == 300)
        #expect(height(docked, web: CGRect(x: 0, y: 60, width: 400, height: 740)) == 300)
        #expect(height(docked, web: CGRect(x: 0, y: 0, width: 400, height: 700)) == 200)
        #expect(height(CGRect(x: 0, y: 740, width: 400, height: 60)) == 0)
        #expect(height(CGRect(x: 40, y: 300, width: 320, height: 260)) == 0)
        #expect(height(.zero) == 0)
    }

    /// `KeyboardMove.bezier` against the spring it stands for.
    @Test func theCurveIsNearTheKeyboards() {
        let curve = KeyboardMove.bezier(7), end = 1 - 10.03 * exp(-9.03)
        func at(_ u: Double, _ a: Double, _ b: Double) -> Double { 3 * u * (1 - u) * (1 - u) * a + 3 * u * u * (1 - u) * b + u * u * u }
        for step in 0...200 {
            let u = Double(step) / 200, s = at(u, curve[0], curve[2])
            #expect(abs(at(u, curve[1], curve[3]) - (1 - (1 + 9.03 * s) * exp(-9.03 * s)) / end) < 0.03)
        }
    }

    /// As the system says it, before the keyboard moves. The frames are those of the screen.
    @Test func thePageHearsOfTheKeyboardBeforeItMoves() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let shell = Shell.make()
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let web = shell.page.webView
        for _ in 0..<1200 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
        let screen = window.screen.bounds
        func keyboard(_ height: CGFloat, y: CGFloat? = nil, curve: Int = 7, duration: TimeInterval = 0.3833) {
            // Not posted: the shells of the tests that run meanwhile would hear it too.
            shell.keyboardMoves(Notification(name: UIResponder.keyboardWillChangeFrameNotification, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: y ?? screen.height - height, width: screen.width, height: height),
                UIResponder.keyboardAnimationDurationUserInfoKey: duration, UIResponder.keyboardAnimationCurveUserInfoKey: curve]))
        }
        func heard() async throws -> [String]? {
            try await web.callAsyncJavaScript("return window.heard", contentWorld: .page) as? [String]
        }
        _ = try await web.callAsyncJavaScript("""
            window.heard = []
            petalbookShell.on('keyboard', (k) => window.heard.push([k.height, k.duration, k.curve].join(' ')))
            """, contentWorld: .page)
        #expect(try await web.callAsyncJavaScript("return petalbookShell.events.includes('keyboard')", contentWorld: .page) as? Bool == true)
        keyboard(330)
        keyboard(330) // Said twice by the system, once by us.
        keyboard(380) // A row of candidates.
        keyboard(330, y: screen.height - 600) // Floating.
        keyboard(330)
        keyboard(60) // The strip of a keyboard on the desk.
        keyboard(330, curve: 2)
        keyboard(330, y: screen.height)
        let own = "383 0.3,0.54,0.09,0.99"
        #expect(try await heard() == ["330 \(own)", "380 \(own)", "0 \(own)", "330 \(own)", "0 \(own)", "330 383 0,0,0.58,1", "0 \(own)"])
        // When the system said it, not when the page heard it: here the page is busy meanwhile.
        _ = try await web.callAsyncJavaScript("petalbookShell.on('keyboard', (k) => { if (k.height) window.late = [k.began, Date.now()] })", contentWorld: .page)
        web.evaluateJavaScript("{ const until = Date.now() + 80; while (Date.now() < until); }", completionHandler: nil)
        let before = Int(Date.now.timeIntervalSince1970 * 1000)
        keyboard(330)
        let after = Int(Date.now.timeIntervalSince1970 * 1000)
        let late = try #require(try await web.callAsyncJavaScript("return window.late", contentWorld: .page) as? [Int])
        #expect((before...after).contains(late[0]) && late[1] > after)
        keyboard(330, y: screen.height)
        // Who starts to listen while it is up hears it at once, and has nothing to move with.
        keyboard(330)
        #expect(try await web.callAsyncJavaScript("let now = 'nothing'; petalbookShell.on('keyboard', (k) => { now = [k.height, k.duration, k.began].join(' ') }); return now",
                                                  contentWorld: .page) as? String == "330 0 ")
        // A turn: gone and there again within some milliseconds, and later as high as the turned window has it.
        _ = try await web.callAsyncJavaScript("window.heard.length = 0", contentWorld: .page)
        keyboard(0, y: screen.height, duration: 0)
        keyboard(330, duration: 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await heard() == [])
        keyboard(224, duration: 0)
        // Gone for good, with nothing that moves.
        keyboard(0, y: screen.height, duration: 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await heard()?.map { $0.split(separator: " ").prefix(2).joined(separator: " ") } == ["224 0", "0 0"])
    }

    /// Without a change of ours within its animation the system takes the keyboard of an iPad's window away at once. That it
    /// does not is only seen on a device: here, that something of ours goes with it.
    @Test func somethingMovesWithAKeyboardThatGoes() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let shell = Shell.make()
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let screen = window.screen.bounds
        func keyboard(up: Bool) {
            shell.companion.layer.removeAllAnimations()
            UIView.animate(withDuration: 0.3833) {
                // Not posted: the shells of the tests that run meanwhile would hear it too.
                shell.keyboardMoves(Notification(name: UIResponder.keyboardWillChangeFrameNotification, userInfo: [
                    UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: up ? screen.height - 330 : screen.height, width: screen.width, height: 330),
                    UIResponder.keyboardAnimationDurationUserInfoKey: 0.3833, UIResponder.keyboardAnimationCurveUserInfoKey: 7]))
            }
        }
        func duration() -> TimeInterval? {
            shell.companion.layer.animationKeys()?.first.flatMap { shell.companion.layer.animation(forKey: $0)?.duration }
        }
        for _ in 0..<2 {
            keyboard(up: true)
            keyboard(up: false)
            #expect(duration() == 0.3833)
        }
    }

    /// Left alone, the system asks at every shake, on any page.
    @Test func aShakeOffersToUndoOnlyWhileTheKeyboardIsThere() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let app = UIApplication.shared
        app.applicationSupportsShakeToEdit = true // As the system has it.
        let shell = Shell.make()
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        #expect(!app.applicationSupportsShakeToEdit)
        let screen = window.screen.bounds
        func keyboard(_ height: CGFloat, y: CGFloat) {
            // Not posted: the shells of the tests that run meanwhile would hear it too.
            shell.keyboardMoves(Notification(name: UIResponder.keyboardWillChangeFrameNotification, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: y, width: screen.width, height: height)]))
        }
        keyboard(330, y: screen.height - 330)
        #expect(app.applicationSupportsShakeToEdit)
        keyboard(330, y: screen.height)
        #expect(!app.applicationSupportsShakeToEdit)
    }

    /// The system moves the page up as the keyboard comes. Not one that says that it brings the text into view itself.
    @Test func aPageThatAsksForItIsHeldStillOverTheKeyboard() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let shell = Shell.make()
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let web = shell.page.webView, scroll = web.scrollView, screen = window.screen.bounds
        for _ in 0..<1200 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
        func keyboard(_ up: Bool) {
            // Not posted: the shells of the tests that run meanwhile would hear it too.
            shell.keyboardMoves(Notification(name: UIResponder.keyboardWillChangeFrameNotification, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: up ? screen.height - 330 : screen.height, width: screen.width, height: 330),
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.3833, UIResponder.keyboardAnimationCurveUserInfoKey: 7]))
        }
        func still(_ on: Bool) async throws {
            _ = try await web.callAsyncJavaScript("document.documentElement.toggleAttribute('data-page-still', on)", arguments: ["on": on], contentWorld: .page)
            for _ in 0..<50 where shell.pageIsStill != on { try await Task.sleep(for: .milliseconds(20)) }
            #expect(shell.pageIsStill == on)
        }
        func moved() -> CGFloat {
            scroll.contentOffset = CGPoint(x: 0, y: 40)
            defer { scroll.contentOffset = .zero }
            return scroll.contentOffset.y
        }
        try await still(false)
        keyboard(true)
        #expect(moved() == 40)
        try await still(true)
        #expect(moved() == 0)
        keyboard(false)
        #expect(moved() == 40)
        keyboard(true)
        shell.documentStarts()
        #expect(moved() == 40)
    }
}

/// The system's word that the window turns.
@MainActor private final class Turn: NSObject, UIViewControllerTransitionCoordinator {
    private var alongside: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?
    func begin() { alongside?(self) }

    func animate(alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                 completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?) -> Bool {
        alongside = animation
        return true
    }
    func animateAlongsideTransition(in view: UIView?, animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                                    completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?) -> Bool { false }
    func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    let isAnimated = true, presentationStyle = UIModalPresentationStyle.none, initiallyInteractive = false
    let isInterruptible = false, isInteractive = false, isCancelled = false, transitionDuration = 0.3
    let percentComplete: CGFloat = 0, completionVelocity: CGFloat = 0, completionCurve = UIView.AnimationCurve.easeInOut
    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
    func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }
    let containerView = UIView(), targetTransform = CGAffineTransform.identity
}
