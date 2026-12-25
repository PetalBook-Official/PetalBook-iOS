# M0: the web editor in a web view

[简体中文](m0-editor.zh-CN.md)

**Status: tested on an iPhone. The feel of scrolling and iPad are still open.** Device: iPhone 18 Pro Max, iOS 27.2.1. Simulator: iPhone 18 Pro,
iOS 27.2. Sample data: Core `dbefb82`, `npm run dev:mock:accounts`, with
[`m0/core-fixes.patch`](m0/core-fixes.patch) applied to a copy of Core.

**So far nothing stands against the web editor in a web view.** Two faults of
the web make editing unusable as it is; both are small and fixed by the patch.

"UI test" is a check in `PetalBookUITests`. The rest was seen by hand or on
screenshots.

| Check | Result | On | Fix in |
|---|---|---|---|
| The system's row above the keyboard | Removed. Pass | iPhone | Shell, done |
| Our bar above the keyboard | Missing; with the patch, directly above the keyboard. Fault | Fault: simulator. Patched: iPhone | [Core 1 and 2](core-requests.md) |
| Cursor in view after a tap low on the screen, and after 30 lines | Pass, UI test | Both | |
| Pinyin: choosing, delete and Return while composing | Nothing lost or doubled. Pass, UI test | iPhone | |
| Change of keyboard, English to Pinyin | The bar stays in place. Pass | Simulator | |
| Page content under the status bar and the Dynamic Island | The sign-in page leaves no room for them. The web view now starts below | Seen on iPhone. Fixed: unit test on the simulator, editor page on the iPhone | Shell, done |
| 30 lines typed at once | All there once, in order. Pass, UI test | Both | |
| Rotation while writing | Keyboard and text stay, UI test. In landscape the bar is in the side safe area. Fault | Both | [Core 10](core-requests.md) |
| Look of the turn | Broken up: the keyboard and the two bars go and come back, with no smooth change. Fault | Both | [Core 11](core-requests.md); shell, M1 |
| Tap on the status bar | A list goes to the top. A document did not: it scrolls in a box of its own, which WebKit keeps out of this. Now the app moves that box, with the keyboard open too | Fixed: UI test on the simulator | Shell, done |
| Selecting a word, replacing it, undo | Pass, UI test | Both | |
| Menus on a selection | iOS's menu covers the web's own formatting bubble. Fault | iPhone | [Core 9](core-requests.md) |
| To the background and back; app ended and opened again | Text kept. Pass, UI test | Both | |
| Web process ended in the background | Same page, text kept, scroll position lost. Partly | Simulator | Shell, M1 |
| Web process ended in front, right after typing | Same page. The last text was not there, but it is unclear whether it had reached the page. Open | Simulator | [Core 6](core-requests.md) |
| Very fast typing | On the simulator the last letters of a run are sometimes lost: 5 of 30 runs in the editor and 1 of 30 in a plain text field, typed by a test. The page got the keys and did not refuse them, but no text followed. On the iPhone 0 of 30 in each. Probably the simulator; cause not proven | Both | |
| In use | The page jumps when the keyboard opens; the button that closes it looks like iOS's own; some taps show nothing; folders hitch; the blur at the top is in two pieces; uneven buttons in landscape; a cursor taller than the text (simulator); many changes with no transition; a long comparison of drafts fills the screen; the format bar lags behind scrolling; it feels like a web page. Faults | iPhone, by hand | [Core 11 to 21](core-requests.md) |
| First launch | A blank page, probably while iOS asked for the local network. Opening the app again helped. Cause not confirmed | iPhone | Core's loading and connection views, with Try Again ([`shell.md`](shell.md)) |
| Long press on a link | iOS showed the page again in a small window, with the server's address. Fault, fixed: no menu opens | Both; the fix on the simulator only | Shell, done |
| Page layout | Date fields, labels, breadcrumb. Fault | Simulator | [Core 3 to 5](core-requests.md) |
| "Open in new tab" and other `window.open` | Unit tests only: our address opens in the same view, others in the browser | Simulator | |
| Magnifier, dragging a selection, paste, dictation | Pass | iPhone, by hand | |
| Feel of scrolling | **Not tested** | | |
| Floating keyboard (iPad) | **Not tested** | | |

## On a device

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and fill in
   the team and the address of the Mac.
2. In Core: `npm run dev:mock:accounts -- --host`, on a trusted network only.
   Stop it afterwards.
3. Run the app, allow the local network, and record the screen for each check.
4. To end the web process, hold the app's icon and choose "End web process"
   (Debug builds only).

The scheme `PetalBookUITests` does the checks marked "UI test" by itself, in
Xcode or with `xcodebuild test`. The device must be unlocked, have UI automation on in
Settings, Developer, and have the Pinyin keyboard. The tests write into the
sample page, and need the patched Core until its fixes land. The simulator
sometimes loses typing, so there some tests are skipped, not failed, when their
text did not arrive; others fail. A real loss could be skipped too: run a
skipped or failed test on a device.

Over plain http to an address on the network the page is not a secure context,
so the web's own "Copy" buttons may fail there and work over https.
