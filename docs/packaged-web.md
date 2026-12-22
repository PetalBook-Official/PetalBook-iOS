# The interface inside the app

[简体中文](packaged-web.zh-CN.md)

**It works, with conditions.** Every check that was made on the iPhone passed, except
uploads as `FormData` or `Blob`. What was not tried is in the table and under
[Not covered](#not-covered).

The conditions:

1. **Uploads are raw bytes** (`ArrayBuffer`), as Core sends them today. `FormData`
   and `Blob` reach the server empty, and the page is told it went well.
2. **The app downloads the server's files itself.** WebKit's own download refuses the
   scheme ("unsupported URL", seen on the simulator). The app stops the navigation, fetches the file with
   the `URLSession` that carries every `/api` request, and opens the system's window
   to keep it. A `blob:` download works as usual. When a download fails, the test app
   says nothing yet.
3. **No service worker.** Core does not use one.
4. **The page gets no progress of an upload.** `XMLHttpRequest` sends no progress
   events here, so a progress bar would stand still.
5. **Core must not build public addresses from the page's own**: they would begin with
   `petalbook://app`. See [requests 23 and 24](core-requests.md).

Device: iPhone 18 Pro Max. iOS: 27.2.1. Core: `76b5d95`, unchanged.
Core's fixes for the keyboard bar are not in it.

| # | Check | Works / does not / not tested | Evidence |
|---|---|---|---|
| 1 | Open, sign in, edit, save; cookie | Works | UI test: signed in and typed into a page; the draft reached the server (`PUT`, 200) and the text was there after a new start. Writing in comfort needs Core's keyboard fixes, see below the tables. An `HttpOnly` cookie set by the server came back with the requests; `document.cookie` was empty and the page saw no `Set-Cookie` |
| 2 | Uploads (table below) | Raw bytes work; `FormData` and `Blob` do not | Size and SHA-256 at the test server |
| 3 | Live updates | Works | Five messages, one each second, came one by one (0 to 0.16 s late). In the background for 40 s iOS paused the app; on return all missed messages came at once and new ones followed. (An earlier run could not be finished: the device had locked itself.) With the server gone for 10 s the page connected again by itself, named the last message it had, and the test server sent the ones after it; Core's own stream may not go on that way |
| 4 | Pictures, video, downloads | Works; downloads by the app (condition 2) | A picture; a video of 60 s played, moved to 50 s in 0.16 s and played on, with range requests; two downloads of 300 KB, same content, up to the system's window; keeping the file somewhere: not tested. An HTML answer opened from a link became a file, and stayed empty in a frame. "Take Video" in a file field: not tested; the app has no text for the microphone yet |
| 5 | Storage after a restart | Works | `localStorage` and `IndexedDB` held the same value after the app was ended and opened |
| 6 | What needs a secure address | Works, except service workers | `isSecureContext` is true. Copying text, reading the clipboard, copying a picture and `crypto.subtle` work. `navigator.serviceWorker` does not exist. Pasting a picture into the page: not tested |
| 7 | Canceled, cut off, no answer | Works; the device itself without any network: not tested | Canceled: `AbortError` at once, and the app lets go of the request; 200 requests canceled after 0 to 24 ms did no harm. Cut off halfway, or the server gone: `TypeError` at once. No answer, or half of one: `TypeError` after 60 s, the limit of `URLSession`. With airplane mode on and Wi-Fi off the device still reached the Mac through the cable, so that case needs a run without it |
| 8 | Web process ended | Works | UI test: 20 s after the start the process was ended; the same page was back 0.4 s later without a tap. The place in a long page: not tested |
| 9 | Median start: package 0.44 s, address 1.12 s | Works | Table below |

| Upload | Size sent | Size received | Same content | Most memory |
|---|---|---|---|---|
| `FormData`, small | 20,000 | 0 | No | 15 MB |
| `FormData`, about 50 MB | 50,000,000 | 0 | No | 15 MB |
| `Blob`, small | 20,000 | 0 | No | 15 MB |
| `Blob`, about 50 MB | 50,000,000 | 0 | No | 15 MB |
| `ArrayBuffer`, small | 20,000 | 20,000 | Yes | 15 MB |
| `ArrayBuffer`, about 50 MB | 50,000,000 | 50,000,000 | Yes | 160 MB |

Memory is the app's own process; before each upload it held 15 MB. The web process,
which holds the file too, is not in it.

| Start, ms | 1 | 2 | 3 | 4 | 5 | Median |
|---|---|---|---|---|---|---|
| Package | 495 | 532 | 328 | 443 | 356 | **443** |
| Address | 1143 | 1027 | 1126 | 1064 | 1122 | **1122** |

Counted from the start of the app's process, not from the finger on the icon, to the
first page that can be used, by turns, after the app was ended. The address was a
server on the same Wi-Fi, without a cache; over the internet it would be slower.
Two single starts of the package during other checks took 810 and 567 ms.

The editor's own UI tests (a long page, selecting and replacing, rotation) pass in this
form on the iPhone with Core's branch `fix/ios-web-view-editor` (`eea2a22`). Without
those fixes the page is squeezed as in [request 2](core-requests.md).

## Uploads through Core's interface

A picture, a video and a file over 100 MB, put into a page and sent by Core's own code
to a real PetalBook server with accounts (its page limit raised from 10 to 200 MiB),
over plain `http` on the phone's hotspot. iPhone 18 Pro Max, iOS 27.2.1; the interface
from Core `170775e1`, the server with the Core it names, `ffe25cde`.

| File | Result | Most memory, app | Most memory, web process |
|---|---|---|---|
| Picture, 5.5 MB | Stored with the same bytes, **not made smaller** ([request 30](core-requests.md)) | 60 MB | 361 MB |
| Video, 23 MB | Stored with the same bytes | 93 MB | 346 MB |
| File, 150 MB | Stored with the same bytes, in 3 s | 337 MB | 513 MB |

Before each upload the app held 36 MB and the web process about 210 MB, whatever the
file. WebKit's network process already held the file: 148, 10 and 27 MB for the three.
One upload of each.

**Leaving the app** during the upload of the 150 MB file, slowed to 1.5 MB/s, by
opening Settings:

| Away for | What happened |
|---|---|
| 55 s | It went on for 18 s, stood still for 37 s, and went on by itself on return. Stored with the same bytes |
| 127 s | It went on for 18 s and stood still. Cut off 0.3 s after the return |
| Return not recorded | It went on for 18 s and stood still. Cut off 117 s after leaving |

**What became of the two that were cut off is open.** Core sends an upload once more by
itself when its answer is lost and the same server still answers. In the 127 s run no
second attempt and no outcome were seen in the half minute until the app was started
for another check; what the page said was not looked at. In the last run the app
reported nothing after it was left; iOS may have ended it, but no record of that was
found.

**Why they were cut off is open too.** `URLSession` gives up after 60 s in which nothing
moves; Core ends what is under way when it finds that the device slept. That rule did
not end the 55 s run. See [requests 31 and 32](core-requests.md).

The file is not chosen in the system's window: the test app hands it to the page's file
input, as that window would show the files of the person whose phone it is.

## How it is made

[`AppScheme.swift`](../PetalBook/AppScheme.swift) serves `petalbook://app/`: files from
the app's bundle, and `/api/…` through `URLSession` to the server. Redirects are not
followed, cookies stay in the app, and what the server answers is shown neither as a
page nor in a frame. The page sent no `Origin`, `Referer` or `Sec-Fetch-Site` in these
checks; an `Origin` would be replaced by the server's, and `Cookie` and `Referer`
dropped.

## Do it again

```sh
(cd ../PetalBook-Core/web && npm ci)
scripts/web.sh ../PetalBook-Core         # builds Core's web into vendor-web/
mkdir ../results                         # outside the repository
swift tools/packaged-web/video.swift ../results/video.mp4
(cd ../PetalBook-Core/web && npm run dev:mock:accounts)   # in a window of its own
node tools/packaged-web/server.mjs ../results --host
```

`--host` opens the sample data to the local network: only on one you trust, and stop
it afterwards. Set `DEV_ORIGIN` to port 5180 of the Mac. Start the app with
`-PBPath "/probe/?run=all"` (or `run=cut`, then stop the server and start it again), or run `PackagedWebUITests`. Results are written to
`results.jsonl`. `-PBDirect YES` loads the same from the address; `-PBTimeStart YES`
reports the start. All of this is in Debug builds only.

The uploads need a PetalBook server and a test account on it. Their server listens on
the Mac only; the proxy in front of it answers one device. The line to that device is
plain `http`, so the password and the session can be read on the network: use an account
made for this alone, on a network you trust.

```sh
tools/uploads/files.sh ../files
node tools/uploads/server.mjs ../results ../files --listen <the Mac's address> --only <the device's>
TEST_RUNNER_PB_UPLOAD_PASSWORD=… xcodebuild test … -only-testing:PetalBookUITests/UploadUITests DEV_ORIGIN=http://<the Mac's address>:5181
```

`results.mjs` compares what was stored, `memory.mjs` reads a trace of Instruments; both
say how at their start. **Leave the app without a UI test**: under one iOS does not
pause it, and the upload goes on for as long as it takes. Set Auto-Lock to Never, and
wait for `upload began` in `results.jsonl` before leaving:

```sh
xcrun devicectl device process launch --device <id> --terminate-existing -- app.petalbook.ios \
  -PBUpload large.bin -PBUploadAs away.bin -PBUploadRate 1500000 -PBUploadUser … -PBUploadPassword …
xcrun devicectl device process launch --device <id> com.apple.Preferences   # leave
xcrun devicectl device process launch --device <id> app.petalbook.ios       # come back
```

## Not covered

- `https`, `Secure` cookies and the internet: everything ran over plain `http` on a
  local network. Against a real PetalBook server only signing in, making a page and
  uploading were tried; editing ran against Core's sample data.
- Choosing a file in the system's window or from the photo library, and what becomes
  of an upload that was cut off in the background, and what the page says then.
- iPad.
- The rows above that say "not tested".
