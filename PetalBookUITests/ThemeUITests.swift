import XCTest

/// The app's own parts are in the colors of the palette that is chosen in the web (`theme.colors`), as soon as it is chosen.
/// With the sample data of `docs/packaged-web.md`.
@MainActor final class ThemeUITests: XCTestCase {
    private var app: XCUIApplication!

    /// The grounds of Core's palettes (`web/src/lib/palettes.ts`), light and dark.
    private let grounds: [(name: String, light: Int, dark: Int)] = [("Nord", 0xeceff4, 0x2e3440), ("Gruvbox", 0xfbf1c7, 0x282828), ("Default", 0xffffff, 0x0a0a0a)]

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)"]
    }

    /// A phone: the palette is chosen in the settings, which lie over the page and its bar; light and dark are on Me, with
    /// the bar under them.
    func testTheStripAndTheBarAreInThePalette() throws {
        app.launch()
        _ = app.signIn()
        try XCTSkipIf(isWide, "no bar of the app's in a wide window")
        app.systemBar.buttons["Me"].tap()
        for palette in grounds {
            openSettings()
            let preferences = app.webViews.links.matching(NSPredicate(format: "label BEGINSWITH 'Preferences'")).firstMatch
            XCTAssertTrue(preferences.waitForExistence(timeout: 15))
            preferences.tap()
            choose(palette.name)
            // The change takes 200 ms.
            XCTAssertTrue(wait(for: palette.light) || wait(for: palette.dark, seconds: 0.5), "\(palette.name): the strip at the top is \(String(strip(), radix: 16))")
            shot("\(palette.name)-chosen")
            for _ in 0..<2 {
                let back = app.webViews.buttons["Back"]
                XCTAssertTrue(back.waitForExistence(timeout: 10))
                back.tap()
                usleep(600_000)
            }
            for (mode, ground) in [("Dark", palette.dark), ("Light", palette.light)] {
                choose(mode)
                XCTAssertTrue(wait(for: ground), "\(palette.name), \(mode): the strip at the top is \(String(strip(), radix: 16)), not \(String(ground, radix: 16))")
                shot("\(palette.name)-\(mode)")
            }
        }
        // Kept: the next start is in them, before the page says anything.
        openSettings()
        app.webViews.links.matching(NSPredicate(format: "label BEGINSWITH 'Preferences'")).firstMatch.tap()
        choose("Gruvbox")
        choose("Dark")
        XCTAssertTrue(wait(for: 0x282828))
        app.terminate()
        app.launch()
        // The picture of the start is first, for as long as it takes; no ground of another look is seen after it.
        let deadline = Date.now.addingTimeInterval(20)
        var seen = strip()
        while !isNear(seen, 0x282828), Date.now < deadline {
            XCTAssertTrue(grounds.allSatisfy { !isNear(seen, $0.light) && !isNear(seen, $0.dark) }, "started in \(String(seen, radix: 16))")
            seen = strip()
        }
        XCTAssertTrue(isNear(seen, 0x282828), "started in \(String(seen, radix: 16))")
        shot("started-again")
        XCTAssertTrue(app.systemBar.buttons["Me"].waitForExistence(timeout: 30))
        shot("started-again-loaded")
        app.systemBar.buttons["Me"].tap()
        openSettings()
        app.webViews.links.matching(NSPredicate(format: "label BEGINSWITH 'Preferences'")).firstMatch.tap()
        choose("Default")
        choose("Match system")
        XCTAssertTrue(wait(for: 0xffffff) || wait(for: 0x0a0a0a, seconds: 1))
    }

    /// A wide window: the app draws no bar there, only the strip at the top. The settings are a dialog, and what is behind it
    /// is dimmed, the strip with it: the strip is right when it is one with the page under it, and that is the palette's.
    func testTheStripIsInThePaletteInAWideWindow() throws {
        app.launchArguments += ["-PBPath", "/settings/preferences"]
        app.launch()
        try XCTSkipUnless(isWide, "a narrow window")
        signIn()
        var seen: Set<Int> = []
        for mode in ["Light", "Dark"] {
            choose(mode)
            for palette in grounds {
                choose(palette.name)
                XCTAssertTrue(waitForOne(), "\(palette.name), \(mode): the strip at the top is \(String(strip(), radix: 16)), the page under it \(String(page(), radix: 16))")
                XCTAssertTrue(seen.insert(strip()).inserted, "\(palette.name), \(mode): the strip is as it was for another")
                shot("wide-\(palette.name)-\(mode)")
            }
        }
        choose("Gruvbox")
        XCTAssertTrue(waitForOne())
        let kept = strip()
        // Without the dialog the strip is the palette's ground itself.
        app.webViews.buttons["Close settings"].firstMatch.tap()
        XCTAssertTrue(wait(for: 0x282828), "the strip is \(String(strip(), radix: 16))")
        shot("wide-closed")
        app.terminate()
        app.launch()
        XCTAssertTrue(wait(for: kept, seconds: 12) || wait(for: 0x282828, seconds: 1), "started in \(String(strip(), radix: 16))")
        shot("wide-started-again")
        choose("Default")
        choose("Match system")
        XCTAssertTrue(waitForOne())
    }

    /// The strip and the page under it are one color, and stay so.
    private func waitForOne() -> Bool {
        let deadline = Date.now.addingTimeInterval(3)
        var last = -1
        repeat {
            usleep(150_000)
            let now = strip()
            if isNear(now, page()), now == last { return true }
            last = now
        } while Date.now < deadline
        return false
    }

    private var isWide: Bool { app.frame.width >= 700 }

    private func signIn() {
        let web = app.webViews
        let name = web.textFields["Email or username"], skip = web.buttons["Skip"], there = web.otherElements.matching(NSPredicate(format: "label == 'Nord' AND value IN {'0', '1'}")).firstMatch
        let deadline = Date.now.addingTimeInterval(120)
        while Date.now < deadline {
            if skip.exists {
                skip.tap()
            } else if name.exists {
                name.tap()
                name.typeText("admin\n")
                let password = web.secureTextFields.firstMatch
                XCTAssertTrue(password.waitForExistence(timeout: 30))
                password.tap()
                password.typeText("petalbook-admin\n")
                _ = password.waitForNonExistence(timeout: 10)
            } else if there.exists {
                if !skip.waitForExistence(timeout: 2) { return }
            } else {
                sleep(1)
            }
        }
        XCTFail("the preferences did not appear")
    }

    /// Light and dark are at the end of Me, and the way to the settings is far above, under the clock by then.
    private func openSettings() {
        let settings = app.webViews.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "no way to the settings")
        for _ in 0..<5 where settings.frame.minY < 100 { app.webViews.firstMatch.swipeDown() }
        XCTAssertGreaterThanOrEqual(settings.frame.minY, 100, "the settings stayed under the clock")
        settings.tap()
    }

    /// One of a set of choices: a palette, or light and dark.
    private func choose(_ name: String) {
        let choice = app.webViews.otherElements.matching(NSPredicate(format: "label == %@ AND value IN {'0', '1'}", name)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 15), "no \(name)")
        // Only once it has come to rest: a dialog that opens says other places on its way.
        var place = CGRect.null
        for _ in 0..<40 {
            usleep(150_000)
            let now = choice.frame
            if now == place {
                if now.width > 400 || now.maxY <= app.frame.maxY - 100 { break }
                app.webViews.firstMatch.swipeUp(velocity: .slow)
            }
            place = now
        }
        if place.width < 400 {
            choice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            // In the dialog of a wide window a palette is said to be as large as all of them together, and elsewhere. Its
            // heading is where it is said to be: the palettes are under it, two in a row, 80 points from row to row.
            let heading = app.webViews.staticTexts["Color theme"].firstMatch.frame
            let row = CGFloat(["Default", "Nord", "Gruvbox"].firstIndex(of: name)!)
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: heading.minX + 100, dy: heading.minY + 84 + 80 * row)).tap()
        }
        for _ in 0..<30 where choice.value as? String != "1" { usleep(100_000) }
        XCTAssertEqual(choice.value as? String, "1", "\(name) is not chosen")
    }

    private func wait(for color: Int, seconds: Double = 3) -> Bool {
        let deadline = Date.now.addingTimeInterval(seconds)
        repeat {
            if isNear(strip(), color) { return true }
            usleep(100_000)
        } while Date.now < deadline
        return false
    }

    private func isNear(_ a: Int, _ b: Int) -> Bool {
        [16, 8, 0].allSatisfy { abs((a >> $0 & 0xff) - (b >> $0 & 0xff)) <= 3 }
    }

    /// The color at the left of the strip at the top, beside the clock: the shell's own ground, not the page's.
    private func strip() -> Int { color(x: 6, y: 14) }

    /// The page's own ground, at its left edge under its buttons at the top.
    private func page() -> Int { color(x: 6, y: 130) }

    private func color(x: CGFloat, y: CGFloat) -> Int {
        let image = XCUIScreen.main.screenshot().image.cgImage!
        let scale = CGFloat(image.width) / app.frame.width
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x * scale, y: -CGFloat(image.height) + y * scale + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
        return Int(pixel[0]) << 16 | Int(pixel[1]) << 8 | Int(pixel[2])
    }

    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
