# Updates of the interface

[简体中文](interface-updates.zh-CN.md)

The app's half of §10 of Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md#10-updates-and-compatibility).
**It works against a test server, and is off in Release** until there are real keys.
Core's web calls `app.ready` (Core PR 261). Every update has to be built from a Core that
does (PR 261 or later), else each app leaves it after 20 seconds, and for good at the third start.
If the interface in the package does not call it, the app only asks for updates later,
after 25 seconds in front.

What the app needs of the call: it comes well within 20 seconds even when the server does
not answer, and it does not come from an interface that crashed. Core's web does so: a
loading view counts only after a wait, so the call comes at the latest about 10 seconds
after the start. The app's 20 seconds, and the 12 after which a start cut short counts,
must not be made shorter than that allows.

## What happens

1. At `app.ready`, or after 25 seconds in front if it does not come, and then every
   6 hours, the app fetches `/app/ui/ios.list`
   from its server, without cookies and without following redirects. Its first line is the
   Base64 of the 64 bytes of the signature; after one line feed comes the list, and every
   byte of it is signed. So an interface that no longer reports still gets its correction.
   While a new one is on trial, nothing is asked for.
2. It checks the signature before it reads anything in the list, then the platform and
   `serial`: not lower than the last one accepted from the same key, and above the lowest one
   built into the app. A first line that is missing or is anything else is refused.
   A fetched version that has not had a good start yet and is no longer offered is deleted
   at once. This is the fast way to withdraw a bad version; one that is in use is only
   replaced by a higher one.
3. It takes the newest interface for its own version, if that is newer than what it has,
   also than the interface in the package, and did not fail before. It checks size and hash and unpacks into a new folder.
4. The next start uses it. If `app.ready` does not come within 20 seconds, the last good
   one comes back at once. It gets a new web view, so this also works when the new
   interface hangs, and no swipe brings that one back. The seconds count while the app is
   in front, and only from when the page has begun to load: iOS can take long to start its
   process, which says nothing about the interface. A page that has not begun after 60
   seconds in front is left as well, without a miss.
5. That is a miss, not yet a failure, as the device may have been busy: the next start
   tries the version again. A start that ends before the 20 seconds is a miss too if the
   interface was in front for at least 12 of them. After the third miss the version has
   failed and is not tried again. A start that nobody saw does not count. After each start
   that was cut short, the next one shows the last good interface, in case the new one ends
   the app.
6. A page that cannot be loaded, or whose process ends twice within 10 seconds, has failed
   at once: that is no matter of time.

An archive with the right hash that cannot be unpacked would be as wrong the next time:
its version counts as failed and is not fetched again, so the corrected one needs a higher
version. In Low Data Mode the archive is not fetched.

An error at any step leaves the present interface as it is. The next try is after 6 hours
or at the next start. If the state on the disk cannot be read, the app uses its own
interface for this start and changes nothing.

## The two keys

The app holds two public keys, the one in use and one in reserve, and takes a list that
either of them signed. It remembers which one vouched for what it holds. The reserve is for
the day the first one is lost or stolen:

- Once a list of the reserve was accepted, the first key is refused for good, also after a
  restart, after an update of the app and when updates are turned off and on.
- At that moment `serial`, the good and the next version, the count of starts and the failed
  versions begin anew: whoever had the first key may have signed the largest numbers there
  are. The lowest `serial` of the build holds all the same.
- Nothing changes under the open page. What was fetched and is not running is deleted at
  once, and nothing more is fetched until the next start. That start shows the app's own
  interface, deletes the old one and fetches from the reserve's list; the start after has it.
- A trial that is running then keeps nothing with `app.ready`, and without it the app's own
  interface comes back.
- All of it is written to the disk before it counts. With a full disk the old state stays
  whole.

A later app with the keys R and N, where R was the reserve and has taken over, keeps what it
remembers and no longer knows the first one. A state whose key is neither of the two begins
anew.

| File | What it does |
|---|---|
| [`InterfaceUpdates.swift`](../PetalBook/InterfaceUpdates.swift) | List, signature, choice, download |
| [`Interfaces.swift`](../PetalBook/Interfaces.swift) | Which interface is shown, the trial, the way back |
| [`ZipArchive.swift`](../PetalBook/ZipArchive.swift) | Unpacking. iOS can inflate (`Compression`) but has no public zip reader, so this reads the little that is needed. No library was added |

## Settings of the build

In `Config/Release.xcconfig`, all below its `#include`, so that `Config/Local.xcconfig`
cannot replace them:

- `INTERFACE_UPDATES`: `NO` turns updates off. What was fetched before is then not used
  either, and is deleted.
- `INTERFACE_KEY` and `INTERFACE_RESERVE_KEY`: the two public keys, 64 hex digits each. A
  Release build with updates on stops with an error if one is missing or not valid, or if both
  are the same key. Such settings turn updates off in the app as well.
- `INTERFACE_LOWEST_SERIAL`: lists with this `serial` or a lower one are refused. So an
  app that was installed again, and remembers no `serial`, takes no old list either.

**The version of an interface** is the moment it was built, in UTC: `YYYYMMDD.HHMMSS`.
Versions are compared as numbers. That of the interface in the package is in
`vendor-web/version.txt`, which Core's tool writes: `scripts/web.sh` runs
`go run ./scripts/interface stamp web/dist` after the build. A changed Core, new files
included, or one without the tool, gives none. A Release build with updates on stops without
it; a Debug build warns and does without updates.

The server is always the one in `build/server.json`. Only Debug builds take keys at the
start (`-PBInterfaceKey`, `-PBInterfaceReserveKey`); that code is not in Release. A Debug
build takes them from `Config/Local.xcconfig` too.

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
2. Run `scripts/web.sh` with the released Core, not changed and with its tool, and look at
   the version that it prints. It must not be lower than that of the app before.
3. Raise the version or the build of the app: only then are the fetched interfaces dropped.
4. If the keys change: after the reserve has taken over, it becomes `INTERFACE_KEY` and a new
   one `INTERFACE_RESERVE_KEY`; apps keep what they remember. With two new keys everything
   the app remembers begins anew.

For an update of the interface:

1. Go through the changes: only faults, wording, looks and speed, and no new entry, page or
   call (guideline 2.5.2). Anything else waits for a release of the app.
2. Build it from a Core that calls `app.ready` (Core PR 261 or later): each app leaves one
   without the call after 20 seconds, and for good at the third start.
3. Its version is the moment it is built, so higher than every one before. It has to be
   higher than the one in the package too.
4. Raise `serial` with every list, also when a version is only taken off, and whichever key
   signs.
5. Sign with the key in use. With the reserve only when that one is lost or stolen, and from
   then on only with the reserve.

## Before updates are turned on

Everything that is missing, in an order that works. "iOS" is this repository, "Core" and
"Server" the maintainer's side. Only step 3 is done.

| # | Step | Who | Needs | Done when |
|---|---|---|---|---|
| 1 | The test server for devices and real answers is made (`--host`, `--keys`, `--api`), and not yet tried on a device | iOS | | A Debug build with `DEV_ORIGIN` and both keys set for the test server, opened from the Home Screen of a real iPhone, uses the fetched interface at the next start |
| 2 | Core reports `app.ready` (Core PR 261, merged), and that Core is in `vendor-web` | Core, iOS | 1 | The Core in `vendor-web` contains PR 261 and PR 241. Its real interface, given as an update, is kept after 20 seconds, with the server answering and without a network |
| 3 | **Done.** A silent server is no exception: an interface that does not report within 20 seconds is left, for good at the third start, and a start cut short counts from 12 seconds in front, as without a network a good interface needs about 10 to report | iOS | | A test: an interface that reports after 10 seconds and is closed after 7, three times in a row, has not failed |
| 4 | The steps of a release say: the interface in the package is higher than that of the app before **and** than every update published; with a new app, the update for older ones carries `before` | iOS | 3 | Both languages say so |
| 5 | Core's tool, made in Core PR 247: it writes `web/dist/version.txt` and `navEntries.json`, packs an interface, and writes and signs the list, one file with the signature on its first line. The version is the UTC moment of building, made in one place | Core | | The number in the file and in the list are the same. The app takes a list and an archive made by the tool, and refuses each after one byte is changed (a test below, with `PB_TOOL_OUTPUT`). A correction can be built from the Core of a released app without what came to `main` since. The tool refuses a version or a `serial` that is not higher than all published ones |
| 6 | Two key pairs, the one in use and the reserve. No private key lies on the server or in a repository, and the reserve's is kept apart from the other. It is settled who may sign and where the copies are kept. First key **lost or stolen**: publish a list signed with the reserve, at once after a theft, and release an app with the reserve first and a new reserve. An app that has not taken a list of the reserve, or was installed anew, still trusts a stolen key until it is updated from the store. Reserve lost or stolen: an app release with a new reserve. Both: an app release with new keys, and apps not updated get no more corrections | The owner decides, the maintainer carries it out | 5 | The two public keys are in `INTERFACE_KEY` and `INTERFACE_RESERVE_KEY`, and a list signed with either private one is taken |
| 7 | The official server gives out `/app/ui/ios.list` and the archives over `https`, without a redirect and without cookies | Server | 5, the official server online | Both arrive unchanged, byte for byte. Archives are put up first and never overwritten; the list is replaced in one step, and no cache serves an old one. Without a list the answer is an error, and the app keeps the interface it has |
| 8 | A short fade and a quiet notice when the last good interface comes back. No fade under Reduce Motion | iOS; the owner looks at it | Words from Core | Pictures and a recording in both languages, light and dark; a test for Reduce Motion |
| 9 | Decide: is a good interface that later does not start left as well? | Owner | | The row marked "open" below has an answer, and a test if the app changes |
| 10 | Try it on a real iPhone and iPad with a Debug build and the test server | iOS; the owner lends the devices | 1, 3, 8, 9 | On each: fetched and used at the next start; a hanging one left after 20 seconds; closed early, locked and in the background during the trial; no network; Low Data Mode; an app update over it. The table of tests names device and system |
| 11 | Rehearse with the official server and a Release build that gets `INTERFACE_UPDATES=YES` on the command line, before any app with updates on is given out: a correction, a bad version, its withdrawal, and the correction of that | iOS, Server; **the owner agrees first** to every list on the official server and to anything that goes to TestFlight | 4, 6, 7, 10 | The correction is used at the next start. The bad one is left after 20 seconds. On a second device that has fetched it and not started it, the withdrawal deletes it. The higher correction is used on both. At the end no rehearsal version is on offer, and the last `serial` and the highest version are written down for step 13 |
| 12 | Read guideline 2.5.2 again and accept the risk that is left in the review | Owner | Just before the app is sent in | A yes from the owner, with the date |
| 13 | `INTERFACE_UPDATES = YES` and the lowest `serial` in `Config/Release.xcconfig`, where both keys already stand below the `#include`, so that `Local.xcconfig` replaces none of them. Then the steps of a release above | iOS; **the owner says when** | 1 to 12 | `scripts/check-web.sh` passes with updates on. In the `Info.plist` of the archived app, `PBInterfaceKey` and `PBInterfaceReserveKey` are exactly the public keys of step 6 and `PBInterfaceLowestSerial` the last published `serial`. The app contains the address in `build/server.json` and no test address |

Not needed for it: the lowest interface version that the server names (§10, point 6),
which comes with sign-in. Merged in Core, and needed in `vendor-web` by step 2: an older
interface keeps drafts that it cannot read (Core PR 241).

## Where §10 leaves something open

The app takes the careful reading. The maintainer confirmed these on 2026-12-23, except for
the row marked "open".

| Open | What the app does |
|---|---|
| `engine`, while the phone has none | An interface that asks for an engine (1 or more) is not taken. |
| Version of the interface in the package | Its real version, written when it is built. An update has to be higher |
| Lists from before the app | Refused by the lowest `serial` built in |
| After an update of the app | Fetched interfaces are dropped, the new app's own is used. `serial` and the versions that failed are kept |
| The start ends before the 20 seconds are over | The next one shows the last good one, the one after it tries again. The third that was in front for 12 seconds is a failure, those counted that were left after 20 seconds. One that ends the app sooner is not counted: it comes back at every other start until it is taken off the list |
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
| Wrong signature, list changed after signing, a first line that is missing or not exactly the signature's, lower `serial`, other platform | Refused |
| A list of the reserve key | Taken; the first key is refused from then on, also after a restart, updates off and on, and an app update. Nothing changes under the open page; a full disk leaves the old state whole |
| The first key signed the largest `serial` and a huge version, then the reserve a normal one | Taken, and used after the next start |
| A trial during the change of keys | Nothing of it is written back; without `app.ready` the app's own comes back |
| A later app with the reserve as its first key | Keeps what it remembers, refuses the old first key; the new reserve takes over in the same way |
| No reserve, not valid, or the same key twice | Updates off in the app |
| Interface for another app version, not newer than the one in use or in the package, or that needs an engine | Not fetched |
| A list at or below the lowest `serial`, on an app that remembers none | Refused |
| A fetched version that is taken off the list, also after a trial that was cut short; one in use | Deleted at once; stays |
| 25 seconds in front without `app.ready`; with it | Asks then; asks at once |
| Three starts of 12 seconds without `app.ready`; of 11 seconds; with it at the third | Failed; not counted; good |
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
| App updated, both keys changed, updates turned off | As above |
| No `app.ready`; too late; in time; in the background; start cut short | As above |
| Reports after 10 seconds, closed after 7, three times | Not failed |
| No `app.ready` within 20 seconds, at three starts | The last good one comes back each time; tried again twice without being fetched again; failed at the third |
| The same, and then taken off the list | Deleted at once |
| 50 seconds before the page begins to load, then `app.ready` after 19 | Good |
| A page that never begins to load, at four starts | Left after 60 seconds each time, no miss |
| A page that fails | Failed at once |
| Whole app: fetched, used at the next start, a silent one left after 20 s, at the third start for good, not fetched again, not used without keys | Passed (UI test) |
| Whole app: an update of the reserve key after one of the first | Not shown under the open page; the next start shows the package's interface, the one after it the update; the first key is refused (UI test) |
| Whole app: one whose script never ends | Left after 20 s (UI test) |
| Core's real interface (13 MB) as an update, when the list was still two files | Fetched and shown; left after 20 s, as it did not call `app.ready` then |
| The same built, packed and signed by Core's tool from the branch of Core PR 238 (closed; its work came in with PR 261, and the merged code has not been checked this way), with Core's sample server behind it (`--dir`, `--api`) | Fetched, used at the next start, reported, and kept after 28 s |
| That archive with one byte changed, in the whole app | Refused, nothing left over |
| Release build | No test address; updates off. With updates on, it stops for a missing, equal or bad key |
| Keys and settings in `Local.xcconfig` (`xcodebuild -showBuildSettings`) | Debug takes them; Release does not |
| A list and archive made by Core's tool; each with one byte changed in several places | Taken; refused |

**Can the tests fail?** The checks were taken out of the code and put back, 24 of them one at a
time, and each time a test failed: size limits, hash, redirect, "not newer", cookies, the
new app, the key, the full disk, the end of the trial, the state, and the bytes of a path.
The others (signature, `serial`, platform, app version, engine, address, kinds of files in
the archive) were left out all at once in the first run, and their tests failed. A broken
download is noticed by the network, the size, the hash and the unpacker, so its test was
not seen to fail. The tests of the version in the package, the lowest `serial`, the 25
seconds and the withdrawal failed on the code before them. That of the third start was
seen to fail with the counting taken out. The test with the endless script failed before the web view was replaced.
The tests of the one list and of the reserve key failed on the code before them.
Those of the three misses and of the time before the page loads failed with these rules taken out; that of a page that fails did not end.

**Not tested:** a real iPhone or iPad; `https` and a real server; the 6 hours; a Release
build that updates; the bar at the bottom when an update brings other entries; the test server with a real device; a loss of power (only
that each file is synced before it is named); the swipe back with a finger after an
interface was left (only that there is nothing to go back to); Core's `app.ready`
without a network, and when the first start is left for more than a minute. The tests of the
12 seconds passed on the iPhone 18 Pro and iPad Pro 11-inch (M5) simulators, iOS 27.3. There is no test of an interface that is left while
the server does not answer.

## Do it again

```sh
node tools/interface-updates/server.mjs     # port 8431, this computer only; makes new keys each time
xcodebuild test -project PetalBook.xcodeproj -scheme PetalBookUITests \
  -only-testing:PetalBookUITests/InterfaceUpdateUITests \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' 'DEV_ORIGIN=http://localhost:8431'
```

For a real device the server takes `--host` (the local network), `--keys <folder>` (keeps the
test keys, outside every repository) and `--api http://localhost:5173` (Core's sample server).
`--dir <folder>` serves what Core's tool made instead: the folder with `ios.list` and `ios/`.
The server then has no keys: the app needs the public keys that the tool printed.

The other tests run with the scheme `PetalBook` and need no server. For the full disk, set
`TEST_RUNNER_PB_SMALL_DISK` to an empty volume of about 6 MB. For Core's tool, set
`TEST_RUNNER_PB_TOOL_OUTPUT` to a folder with what it made in `public/` (`ios.list` and
`ios/`) and a file `keys`: the public key and the reserve, one on each line.
