# The engine in the app

[简体中文](engine.zh-CN.md)

Core's engine for a phone (`client/phone`) keeps chosen spaces on the device, so that they can be read
without a network. The app has it as a library. **Nothing uses it yet:** there is no switch, the
interface's requests do not reach it, and nothing is fetched in the background.

| Where | What |
|---|---|
| `engine/bind` | A thin Go layer: engines, calls and answers are numbers, all else is strings and bytes |
| `engine/lib` | The same as C functions |
| `scripts/engine.sh` | Builds the library into `vendor-engine/`, which is not committed |
| `PetalBook/Engine.swift` | The Swift side: `Engine`, `Engine.Body` |
| `PetalBook/EngineLife.swift` | The folder, and the pause in the background |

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
- **A token crosses in memory only**, and is never written. The app says one of four things: the token, "not before the
  first unlock", "the server ended the sign-in", or that there is none now.
- **In the background the engine is paused at once.** The app asks the system for time until the work under way has
  ended.
- **Whatever is let go is closed:** an engine, and the body of an answer. A late answer or change finds nobody.
- **A panic in Go ends the app.** Only what answers a read is caught, by Core.
- **Go changes the folder the app is in** as it starts, from `/` to the app's own. Nothing in the app may depend on it.
- **The engine brings its own encryption:** Go's TLS and what it needs are in the app, also while nothing uses the engine.
  What a build tells Apple about encryption has to be decided again, by the owner, before one with it is uploaded.
- **Requests go through Go's network code**, not the system's: they do not follow a proxy set on the device.

## Tests

```bash
cd engine && go test -race ./bind
```

`EngineTests` run with the app's tests. Two of them need a server and are skipped without it. Any PetalBook server that
has the routes of offline copies will do; its data are made up and go when it stops:

```bash
node tools/engine/server.mjs <the server's program>
```

```bash
TEST_RUNNER_ENGINE_SERVER=http://127.0.0.1:8097 xcodebuild test -project PetalBook.xcodeproj -scheme PetalBook -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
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

**Not tested:** a real device, so neither its memory nor the protection of the files, nor that iOS gives the time to
pause; a server over `https`; attachments; an app the system stops in the middle of a copy.
