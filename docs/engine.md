# The engine in the app

[简体中文](engine.zh-CN.md)

Core's engine for a phone (`client/phone`) keeps chosen spaces on the device, so that they can be read
and written in without a network. The app has it as a library.

**It is on in Debug and Test builds only:** `ENGINE_WRITES` in `Config/*.xcconfig`. In a Release build it is in the app, but is
never opened, and the interface is not told of it. Nobody can change that in the app.

| Where | What |
|---|---|
| `engine/bind` | A thin Go layer: engines, calls and answers are numbers, all else is strings and bytes |
| `engine/lib` | The same as C functions |
| `scripts/engine.sh` | Builds the library into `vendor-engine/`, which is not committed |
| `PetalBook/Engine.swift` | The Swift side: `Engine`, `Engine.Body` |
| `PetalBook/EngineLife.swift` | The folders, and the pause in the background |
| `PetalBook/EngineKeeper.swift` | Whose engine is open, and what the page asks for: `copies.set`, `copies.export`, and the sign-out |
| `PetalBook/LocalKeeper.swift` | The engine of the pages without an account |
| `PetalBook/Places.swift` | The two places, and which of them has the page |
| `PetalBook/Reminders.swift` | The reminders of both places, given to the system |
| `PetalBook/EngineNetwork.swift` | The engine's requests, with the system's network |
| `PetalBook/FolderSaver.swift` | The system's window that asks where files are to go |
| `PetalBook/AppScheme.swift` | Hands `/device/api/…` and `/device/local/api/…` of the page to an engine |

## Building

```bash
scripts/engine.sh
```

Run it once before the app is built, and again when `engine/` or the script changed. It needs a Mac with Apple
silicon and Xcode. Go is fetched from go.dev in the version the script names, and checked against its checksum;
Core is the version in `engine/go.mod`. The same sources and Xcode give the same bytes.

To take a newer Core: `go mod edit -replace petalbook.app/core=github.com/PetalBook-Official/PetalBook-Core@<commit>`
and `go mod tidy` in `engine/`, then the tests below.

## What to know

- **One folder for all accounts:** `Library/Application Support/Engine`. It is marked at every start as left out of
  backups, and as readable from the first unlock on. What is made in it is protected like it.
- **One engine, for whoever is signed in.** It is opened as the app starts, and no network is waited for. When somebody else
  signs in, the copies of the person before go; what of them was not sent stays on the device until that person is back.
- **The pages without an account have an engine and a folder of their own:** `Library/Application Support/Pages`, never inside
  `Engine`, so that no sign-out reaches it. It is in the device's own backup, as the pages are nowhere else; only `state` is
  not, which the engine makes again. Both are marked at every start, once the engine is open, and as the app is left. Nothing is made before the person opens these pages.
- **When the page goes from them to the account, their engine is paused once** and goes on: what was typed is then in the
  files, which the account's page can read at `/device/local/api/…`. It may write nothing there but the record of what was
  copied.
- **The page's requests go to it as they are:** the address as it was written, the body as bytes, no cookie and no credential.
  Only our page in the window itself is answered. A body is read whole before the engine sees any of it, and a write that was
  handed over runs to its end, also when the page gives it up or the app is left.
- **A sign-out begins with the engine.** It refuses while something is not sent that nobody was asked about, and then nothing has
  happened. For an export the sign-out first waits for what the page had the engine write. Then the files are
  written to a folder of the app, the person says where they are to go, and the app looks whether they are there. Only then
  anything is deleted, and that folder is emptied in any case. As the engine deletes it writes once more what the server does
  not have: what is in the saved folders already, at the same place and with the same content, is dropped, and anything else
  (of a space on no list, or written after all) is in no engine and on no server any more. It waits in `EngineLeft`, which
  outlives the app, and is offered until it is saved: a window that is closed brings the next one, and so does the next start.
- **What a newer version of the app made is deleted by no sign-out,** also not with `everything`: the engine answers `newer`,
  of an account that opens or not, and the page hears that word. Nothing is deleted. The person can then sign out and leave
  it all on the device (`changes: 'leave'`, the app lists `account.signOut.leave`): the sign-in ends as always, the engine is
  closed and asked nothing, and the folder of the account stays. Whoever signs in with that account after the update has it
  again. A sign-out that was noted down for later and is answered `newer` is not tried again: the note goes.
  An `export` is answered `newer` before anybody is asked where to save the files, where the engine can list what is not
  sent. (Of a copy it cannot list, the sign-out still refuses, but only after that question.) The app's screen that covers
  the page of an account which does not open has the same way out, "Sign out"; it leaves what the page stored too.
- **`places.open` of pages that a newer version saved is rejected with `newer`,** and the page stays. A start in that place
  has no page to say it, so the app says it itself.
- **While the keychain does not answer** it cannot be said who is signed in, and that is not "nobody". A sign-out is then refused
  before anything is deleted, also with `discard`, as the sign-in could not be ended either: `unsent` where something may be
  unsent or that cannot be found out, else `failed`. Only where the engine's folder is empty does it go on.
- **The system may take the app's window away in the background,** and with it the one that asks where files are to go. That
  counts as closed (`canceled`): all is as it was, and the page, which stays, asks again in the window made anew.
- **A link to a file of a kept space** is answered by the engine and offered as a file, like one of the server's.
- **On a metered network the engine decides what waits.** The app only says whether the network costs by the byte, as it
  opens the engine and whenever that changes, and sends every request. The first copy of a space then waits
  (`waits_for_wifi`); changes come and go, and an attachment that somebody opens is fetched.
- **The folders of an export have the date and time in their names.** One saved where another one is would take its place.
- **A token crosses in memory only**, and is never written. The app says one of four things: the token, "not before the
  first unlock", "the server ended the sign-in", or that there is none now.
- **In the background the engine is paused at once.** The app asks the system for time until the work under way has
  ended.
- **Whatever is let go is closed:** an engine, and the body of an answer. A late answer or change finds nobody.
- **A panic in Go ends the app.** Only what answers a read is caught, by Core.
- **Go changes the folder the app is in** as it starts, from `/` to the app's own. Nothing in the app may depend on it.
- **The engine brings its own encryption:** Go's TLS and what it needs are in the app, also while nothing uses the engine.
  The owner answers Apple's question about it after each upload ([release.md](release.md#apples-question-about-encryption)).
- **Requests go through `URLSession`**, with the device's proxies and certificates. No cookies, nothing on the disk, no redirects.
- **The system's log has its warnings and errors** (category `engine`): Core's own fixed sentences, ids, and what kind of error it
  was. No titles, paths, addresses or tokens; `engine/bind/log.go` lets only named fields through.
- **`Licenses.txt`** in the app has the licences of all that the library is made of. The build stops when one is missing.

## Tests

```bash
cd engine && go test -race ./bind
```

`EngineTests` run with the app's tests. Those that need a server are skipped without it. Any PetalBook server that
has the routes of offline copies will do; its data are made up and go when it stops:

```bash
node tools/engine/server.mjs <the server's program>
```

```bash
TEST_RUNNER_ENGINE_SERVER=http://127.0.0.1:8097 xcodebuild test -project PetalBook.xcodeproj -scheme PetalBook -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

What has to hold without a network is gone through with the real app, which is ended in the middle, and with the same
server. The names are those of the cases in the script:

```bash
xcodebuild build -project PetalBook.xcodeproj -scheme PetalBook -destination 'id=<simulator>' DEV_ORIGIN=http://127.0.0.1:8097
```

```bash
node tools/engine/accept.mjs <simulator> [read a b c d e f]
```

`e` puts the engine's folder on a small disk of its own and fills it, so it needs macOS. The sign-out with the system's
window for the files, which is given up once, is `EngineUITests`, with the same server and build:

```bash
TEST_RUNNER_ENGINE_SERVER=http://127.0.0.1:8097 xcodebuild test -project PetalBook.xcodeproj -scheme PetalBookUITests -destination 'id=<simulator>' -only-testing:PetalBookUITests/EngineUITests DEV_ORIGIN=http://127.0.0.1:8097
```

The way into the pages without an account and back, with pictures of what is seen between them, is `PlacesUITests`. It
needs a simulator without the app, and no server:

```bash
xcrun simctl uninstall <simulator> <the app's identifier>
xcodebuild test -project PetalBook.xcodeproj -scheme PetalBookUITests -destination 'id=<simulator>' -only-testing:PetalBookUITests/PlacesUITests
```

## Measured

2026-12-25, Core `ed9c1f68`, Go 1.27.5. The simulator is an iPhone 18 Pro with iOS 27.3, on a Mac.

| | Without | With | More |
|---|---|---|---|
| The app's program, Release for the device, not signed | 1.0 MB | 24.5 MB | 23.6 MB |
| The whole app as a zip | 10.4 MB | 19.6 MB | 9.2 MB |
| Memory after the start, Release, simulator, engine not opened | 22 MB | 29 to 30 MB | 7 to 8 MB |

Go starts with the app, whether the engine is opened or not. That is the last row.

Memory with a space of 2,000 pages of 5 KB, in the test app (Debug, simulator), against the time before it was opened:

| | More |
|---|---|
| Opened | 2 MB |
| Most while the first copy is taken (1.0 to 1.6 s, from the same Mac) | 20 to 23 MB |
| 10 s later | 10 to 14 MB |
| After 50 reads of a page of 0.9 MB and 50 searches | 29 to 35 MB |

With Core `0c074677` (not measured again since) and the names of Go's functions left in, for reports of crashes, the program is 27.7 MB and the zip
20.5 MB.

**Not tested:** a real device, so neither its memory nor the protection of the files, nor that iOS gives the time to
pause; a server over `https`; a real change from Wi-Fi to mobile data; an app the system stops in the middle of a copy.
