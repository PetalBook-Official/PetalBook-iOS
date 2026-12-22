# Updates of the interface

[简体中文](interface-updates.zh-CN.md)

The app's half of §10 of Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md#10-updates-and-compatibility).
**It works against a test server, and is off in Release** until there is a real key.
**Updates must stay off until Core's web calls `app.ready`.** Today it never does, so the
app would leave every update after 20 seconds.

What the app needs of the call: it comes well within 20 seconds even when the server does
not answer, and it does not come from an interface that crashed. Core's branch does so: a
loading view counts only after a wait, so the call comes at the latest about 10 seconds
after the start. The app's 20 seconds must not be made shorter than that allows.

## What happens

1. At `app.ready`, or after 25 seconds in front if it does not come, and then every
   6 hours, the app fetches `/app/ui/ios.json`
   and `/app/ui/ios.json.sig` from its server, without cookies and without following
   redirects. So an interface that no longer reports still gets its correction. While a
   new one is on trial, nothing is asked for.
2. It checks the signature before it reads the list, then the platform and `serial`:
   not lower than the last one accepted, and above the lowest one built into the app.
   A fetched version that has not had a good start yet and is no longer offered is deleted
   at once. This is the fast way to withdraw a bad version; one that is in use is only
   replaced by a higher one.
3. It takes the newest interface for its own version, if that is newer than what it has,
   also than the interface in the package, and did not fail before. It checks size and hash and unpacks into a new folder.
4. The next start uses it. If `app.ready` does not come within 20 seconds, the last good
   one comes back at once and that version is not tried again. It gets a new web view, so
   this also works when the new interface hangs, and no swipe brings that one back.
5. A start that ends before the 20 seconds counts if the interface was in front for at
   least 5 seconds. After the third one the version has failed too. A start that nobody saw
   does not count. After each start that was cut short, the next one shows the last good
   interface, in case the new one ends the app.

An archive with the right hash that cannot be unpacked would be as wrong the next time:
its version counts as failed and is not fetched again, so the corrected one needs a higher
version. In Low Data Mode the archive is not fetched.

An error at any step leaves the present interface as it is. The next try is after 6 hours
or at the next start. If the state on the disk cannot be read, the app uses its own
interface for this start and changes nothing.

| File | What it does |
|---|---|
| [`InterfaceUpdates.swift`](../PetalBook/InterfaceUpdates.swift) | List, signature, choice, download |
| [`Interfaces.swift`](../PetalBook/Interfaces.swift) | Which interface is shown, the trial, the way back |
| [`ZipArchive.swift`](../PetalBook/ZipArchive.swift) | Unpacking. iOS can inflate (`Compression`) but has no public zip reader, so this reads the little that is needed. No library was added |

## Settings of the build

In `Config/Release.xcconfig`:

- `INTERFACE_UPDATES`: `NO` turns updates off. What was fetched before is then not used
  either, and is deleted.
- `INTERFACE_KEY`: the public key, 64 hex digits. A Release build with updates on and no
  valid key stops with an error.
- `INTERFACE_LOWEST_SERIAL`: lists with this `serial` or a lower one are refused. So an
  app that was installed again, and remembers no `serial`, takes no old list either.

**The version of the interface in the package** is in `vendor-web/version.txt`, which
`scripts/web.sh` writes. A Release build with updates on stops without it; a Debug build
warns and does without updates. Core's web does not name its own version: `package.json`
says 0.1.0 while the last tag is v0.3.0. So the script takes the last release's tag and the
number of commits since: `v0.3.0-28-g…` is 0.3.0.28. Tags such as `v0.4.0-rc.1` do not count.
A changed Core, new files included, or one without tags, gives none.
**Core should add** `version.txt` to `web/dist`, with the same number that its tool writes
into the list; the script takes that file first. Until then both have to count alike.

The server is always the one in `build/server.json`. Only Debug builds take a key at the
start (`-PBInterfaceKey`); that code is not in Release.

## What an update may contain

[Guideline 2.5.2](https://developer.apple.com/app-store/review/guidelines/) (read on
2026-12-23) forbids downloaded code that "introduces or changes features or
functionality". So an update for iOS corrects what is
already there: faults, wording, looks, speed. **No new entries, no new pages, no new
calls** to the shell or the server; they wait for a release of the app. Some risk in the
review remains even so.

## Steps of a release

For the app:

1. Set `INTERFACE_LOWEST_SERIAL` to the `serial` of the last list that was published.
2. Run `scripts/web.sh` with the released Core, not changed and with its tags, and look at
   the version that it prints. It must not be lower than that of the app before.
3. Raise the version or the build of the app: only then are the fetched interfaces dropped.
4. If the key is new: everything the app remembers begins anew.

For an update of the interface:

1. Go through the changes: only faults, wording, looks and speed, and no new entry, page or
   call (guideline 2.5.2). Anything else waits for a release of the app.
2. Give it a version higher than every one before and than the one in the package. Never use
   a number again, also not for a version that was withdrawn.
3. Raise `serial` with every list, also when a version is only taken off.

## Before updates are turned on

Open, not made yet:

- A short fade when the last good interface comes back, without it under Reduce Motion, and
  a quiet notice. Today the page changes at once and without a word.
- Core PR 238 in `vendor-web`. Then the exception for a silent server goes in one step: the
  places marked `UNTIL CORE PR 238` in the code, the tests marked "Goes with Core PR 238",
  and the row in the table below.
- A real key and Core's tool for lists and archives.

## Where §10 leaves something open

The app takes the careful reading. The maintainer confirmed these on 2026-12-23, except for
the row marked "open" and the silent server, which is only for now.

| Open | What the app does |
|---|---|
| Form of `.sig` and `sha256` | 64 raw bytes; hex digits |
| Inside the zip | `index.html` at the top, not in a folder |
| `engine`, while the phone has none | An interface that asks for an engine (1 or more) is not taken. The example in §10 has `"engine": 2` for iOS and would be passed over |
| Version of the interface in the package | Its real version, written when it is built. An update has to be higher |
| Lists from before the app | Refused by the lowest `serial` built in |
| After an update of the app | Fetched interfaces are dropped, the new app's own is used. `serial` and the versions that failed are kept |
| Another key in the build | Everything is forgotten, also `serial` and the versions that failed |
| The start ends before the 20 seconds are over | The next one shows the last good one, the one after it tries again. The third that was in front for 5 seconds is a failure. One that ends the app sooner is not counted: it comes back at every other start until it is taken off the list |
| **Until Core PR 238 is in `vendor-web`.** The server is silent: when the 20 seconds end, an `/api` request waits for its answer, or the last one failed | The last good one comes back, but the version gets another try, as above, and the start is not counted. If the silence begins only after 5 seconds and the app is closed before the 20 are over, the start does count, so a healthy version could fail after three such starts. The cost: a broken version comes back for 20 seconds at every other start for as long as the server is silent, for example without a network. §10 says "does not try that version again" without this exception. With that change a healthy interface reports without the server, and the exception goes |
| iOS prepares a start before anybody opens the app | Nothing to do: when iOS prewarms an app, none of the app's own code runs before a person opens it ([About the app launch sequence](https://developer.apple.com/documentation/uikit/about-the-app-launch-sequence), read on 2026-12-23) |
| The end of the trial cannot be written down (full disk) | Tried again every 2 seconds while the app runs. If it ends before that, it counts as a start that ended early |
| The state on the disk is damaged for good | The app's own interface, nothing deleted, and no updates until the app is installed again; to begin anew would forget `serial` |
| The app is in the background | That time does not count for the app. It does count for Core's wait of 10 seconds for the first data, which only makes the report come sooner |
| **Open, for the owner:** a good interface that later does not start | Not watched, and not left: §10 speaks of a new version only. It does ask for a correction after 25 seconds in front |
| A version that is taken off the list after it was fetched | Dropped, unless it had a good start |
| Where archives may lie | Below `/app/ui/` of the same server |
| Limits | List 1 MB, archive 100 MB, unpacked 300 MB |
| `PetalBook-Client` without an engine | `ios/0.1.0 (bridge 1)`, on these requests only; `/api` does not send it yet |

Not made: the lowest interface version that the server names (point 6). It belongs to
opening an account, which comes with sign-in.

## Tests

Made on the iPhone 18 Pro simulator, iOS 27.2, with Core's web from `vendor-web/`.

| What | Result |
|---|---|
| Wrong signature, list changed after signing, lower `serial`, other platform | Refused |
| Interface for another app version, not newer than the one in use or in the package, or that needs an engine | Not fetched |
| A list at or below the lowest `serial`, on an app that remembers none | Refused |
| A fetched version that is taken off the list, also after a trial that was cut short; one in use | Deleted at once; stays |
| 25 seconds in front without `app.ready`; with it | Asks then; asks at once |
| Three starts of 5 seconds without `app.ready`; of 4 seconds; with it at the third | Failed; not counted; good |
| Wrong hash or size, another address, a redirect | Refused |
| A server that sends more than was signed, a list over 1 MB, a signed size over 100 MB | Cut off at the limit, or not fetched |
| Cookies stored in the app or set by the server | Not sent |
| Archive with `..`, an absolute path, a link, a device, two names for one file, also where an accent hides the "/" | Refused; nothing outside the folder |
| Archive cut off at any byte | Refused |
| Archive with any one byte damaged | No crash and nothing outside the folder. The unpacker does not see every damage, as it does not look at the checksums; the hash refuses such an archive before |
| Download cut off | Present one stays; the next try works |
| Full disk at each write in turn: list, `serial`, archive, unpacked files, `state.json`; and on a real volume of 6 MB | Present one stays, nothing left over |
| Full disk when the trial starts or ends | Not tried; written down later |
| State that cannot be read, or is damaged | Nothing deleted and nothing fetched in this start |
| Folder of an interface gone | Fetched again |
| Right hash, but the archive cannot be unpacked | Fetched once, then not again; a higher version is |
| Low Data Mode | Only the setting of the request is tested |
| App updated, key changed, updates turned off | As above |
| No `app.ready`; too late; in time; in the background; start cut short; silent server | As above |
| Whole app: fetched, used at the next start, a silent one left after 20 s, not fetched again, not used without a key | Passed (UI test) |
| Whole app: one whose script never ends | Left after 20 s (UI test) |
| Core's real interface (13 MB) as an update | Fetched and shown; left after 20 s, as it does not call `app.ready` |
| Release build | No test key, no test address; updates off |

**Can the tests fail?** The checks were taken out of the code and put back, 24 of them one at a
time, and each time a test failed: size limits, hash, redirect, "not newer", cookies, the
new app, the key, the full disk, the end of the trial, the state, and the bytes of a path.
The others (signature, `serial`, platform, app version, engine, address, kinds of files in
the archive) were left out all at once in the first run, and their tests failed. A broken
download is noticed by the network, the size, the hash and the unpacker, so its test was
not seen to fail. The tests of the version in the package, the lowest `serial`, the 25
seconds and the withdrawal failed on the code before them. That of the third start was
seen to fail with the counting taken out. The test with the endless script failed before the web view was replaced.

**Not tested:** a real iPhone or iPad; `https` and a real server; the 6 hours; a Release
build that updates; the bar at the bottom when an update brings other entries; Core's list
and archives made by its own tool; a loss of power (only that each file is synced before
it is named); the swipe back with a finger after an
interface was left (only that there is nothing to go back to); Core's `app.ready` together
with the app, also when the first start is left for more than a minute.

## Do it again

```sh
node tools/interface-updates/server.mjs     # port 8431, this computer only; makes a new key each time
xcodebuild test -project PetalBook.xcodeproj -scheme PetalBookUITests \
  -only-testing:PetalBookUITests/InterfaceUpdateUITests \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' 'DEV_ORIGIN=http://localhost:8431'
```

The other tests run with the scheme `PetalBook` and need no server. For the full disk, set
`TEST_RUNNER_PB_SMALL_DISK` to an empty volume of about 6 MB.
