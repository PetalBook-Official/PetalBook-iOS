# M0: the web editor in a web view

[简体中文](m0-editor.zh-CN.md)

**Status: the simulator part is done; nothing here is verified on a real
device yet.** Simulator: iPhone 18 Pro, iOS 27.2. Sample data: Core `dbefb82`,
`npm run dev:mock:accounts`. "Patched" means with
[`m0/core-fixes.patch`](m0/core-fixes.patch) applied to a copy of Core.

**So far nothing stands against the web editor in a web view.** Two faults of
the web make editing unusable as it is; both are small and fixed by the patch.

| Check | Simulator | Result | Fix in |
|---|---|---|---|
| The system's row above the keyboard | Removed | Pass | Shell, done |
| Our bar above the keyboard | Missing; with the patch, directly above the keyboard | Fault | [Core 1 and 2](core-requests.md) |
| Cursor in view when the keyboard opens | Yes, patched | Pass | |
| Pinyin: candidates, choosing, Return while composing, new line, delete | Nothing lost or doubled, patched | Pass | |
| Change of keyboard, English to Pinyin | The bar stays in place | Pass | |
| Web process ended in the background | Same page, text kept, scroll position lost | Partly | Shell, M1 |
| Web process ended in front, right after typing | Same page. The last text was not there, but it is unclear whether it had reached the page | Open | [Core 6](core-requests.md) |
| Page layout | Date fields, labels, breadcrumb | Fault | [Core 3 to 5](core-requests.md) |
| Dictation, floating keyboard (iPad) | Not tested | Device | |
| Selection, magnifier, copy and paste, undo | Not tested | Device | |
| Long page, momentum, tap on the status bar | Not tested | Device | |
| "Open in new tab" and other `window.open` | Unit tests only: our address opens in the same view, others in the browser | Device | |
| Rotation | Not tested | Device | |

## On a device

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and fill in
   the team and the address of the Mac.
2. In Core: `npm run dev:mock:accounts -- --host`, on a trusted network only.
   Stop it afterwards.
3. Run the app, allow the local network, and record the screen for each check.
4. To end the web process, hold the app's icon and choose "End web process"
   (Debug builds only).

Over plain http to an address on the network the page is not a secure context,
so the web's own "Copy" buttons may fail there and work over https.
