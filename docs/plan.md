# The next work

[简体中文](plan.zh-CN.md)

How the app is to behave is in [`shell.md`](shell.md), the working rules are in
[`CONTRIBUTING.md`](../CONTRIBUTING.md). Begin with 1 and 2; take another one while
something builds or runs. A task that waits for something says so; the others do not
depend on each other. Each gets its own branch from `main` and its own pull request, in
the repository whose files it changes.

There is more to take in Core, Server and Desktop, for any machine: Core's
[`docs/next-work.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/next-work.md).

**Done:** the interface in the package works on a real iPhone, with conditions
([`packaged-web.md`](packaged-web.md)).

## 1. The native navigation

Branch `feat/shell-navigation`. The parts of [`shell.md`](shell.md) that do not
depend on sign-in:

- **iPhone:** the bottom bar with Home, Search, New, Notifications and Me. Each tab
  keeps its place, and the bar gives way to the editor's bar while writing.
- **Top bar and back:** native, with the button at the top left and the swipe from the
  left edge. A dialog that is open in the page closes first.
- **iPad:** by the width of the window, a sidebar when wide and the iPhone layout when
  narrow. A change of size keeps the page, the place in it and unsaved text.
- **One navigation only.** The web is getting the same bottom bar on every narrow
  screen (Home, Search, New, Notifications, Me). Inside the app it will hide its own;
  keep the names and the order the same as there.
- **Transitions** are the system's own and follow Reduce Motion.

The contract with the web is §7 of Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md).
Where the web lacks something, leave the place for it in the app and add an entry to
[`core-requests.md`](core-requests.md).

**Not yet:** sign-in, push notifications, the share extension, quick capture (the
button New has its place already) and the app lock.

**Check:** the smallest and the largest iPhone and iPad; on the iPad full screen, half
and one third, in both orientations; light and dark; large text; VoiceOver reads every
button.

**Result:** the branch, the results of the checks, screenshots of each size, and a
recording from a real device: changing tabs, going back, opening the keyboard.

## 2. The keyboard fixes of Core, tried on the iPhone

Core's branch `fix/phone-editor` holds the fixes of requests 1 to 5, 9 to 12, 17 and 20
in [`core-requests.md`](core-requests.md). They were tested in browsers only, and are
merged after they were seen on a real iPhone.

- Build that branch unchanged into the app (`scripts/web.sh`), without
  `docs/m0/core-fixes.patch`. Run every editor test of `PetalBookUITests`.
- Then, on the iPhone, for each of these requests: right, wrong or not tested, with a
  picture or a recording. Upright and on its side; English and Pinyin; a short page
  and a long one.
- Record what only a person can judge (does the page jump when the keyboard opens,
  does the bar follow it smoothly) so that it can be watched.

**Result:** the table of requests in the pull request's text, with the commit of Core.
The files of these fixes are taken by that branch: describe what is wrong, do not fix it beside it.

## 3. A Git library in Go, measured on the iPhone

Whether the phone can have an engine depends on it: iOS cannot start the `git` program.

- A small test app or a test target in `tools/engine-measurement/`, with a Git library
  written in Go alone (go-git is the first candidate), built for iOS with
  `gomobile bind` or as a C archive. It does not go into the app.
- Made-up spaces, never anybody's real pages: 1,000 pages with 2,000 commits, and
  10,000 pages with 20,000 commits, each also with 200 pictures of 2 MB.
- Measure time and the most memory of: the first clone; opening the space; the state of
  the files after one change; committing one page; the history of one page; fetching and
  merging 50 commits; pushing one commit. Five runs each; give the median. Use a Git
  server on the Mac.
- Afterwards `git fsck` on the Mac must find nothing wrong with the repository that the
  phone wrote.
- Note the size the library adds to the app, and what happens when iOS pauses the app
  in the middle of a commit or a fetch.

**Result:** `docs/engine-measurement.md` with its Chinese version: the tables, and at the
top whether it is good enough. Stop and say so if something cannot be done.

## 4. What the package test left open

An iPad; the iPhone without any network and without a cable; "Take Video" in a file field
(the app needs a text for the microphone first); pasting a picture; keeping a downloaded
file and opening it again; the place in a long page after the web process ended. A failed
download needs a message. Add the results to [`packaged-web.md`](packaged-web.md).

`https` and a real server follow with sign-in.

## 5. Updates of the interface, chosen by the app's version

No hurry; after task 1. The rules are §10 of Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md#10-updates-and-compatibility):
one signed list with an interface for each line of app versions, and the app takes the
newest that is for its own version.

- Build the app's half against a small test server and a key made for the test: fetching
  the list, the signature (Ed25519, CryptoKit), `serial`, the choice, size and hash,
  unpacking into a new folder, use at the next start, and the way back to the last good
  interface when `app.ready` does not come within 20 seconds.
- It must refuse: a wrong signature, a lower `serial`, a list for another platform, an
  interface that is not for this app version, a wrong hash, and an archive that writes
  outside its folder. A broken download or a full disk leaves the present interface as
  it is. Each has a test.
- The app works fully without updates, and one setting in the build turns them off.
- Real keys and the real address come later, from the maintainer.

## 6. The desktop app on the Mac, what the first test left open

Beside the other tasks, with the package of the first test and a new empty space: typing
Chinese with an input method (without a pause, pausing while choosing, changing the page
in the middle); the interface in Chinese (English left over, words cut off); pasting from
Pages and Word (headings, bold, lists, tables, pictures). Known already: text saved late
while typing without a pause, the question about an old draft, the vanishing drag handle,
the white window at a download, the tour that comes back.

**Result:** a report for the maintainer, not in this repository: passed, wrong or not
tested, with the steps for what is wrong.

## 7. The new interface on Safari, the iPhone and the iPad

Core's `main` has the new look for narrow screens, the notice for a lost connection and
the motion at sign-in. It was seen in Chrome only. Use Core's mock server
(`npm run dev:mock:accounts` in `web/`).

- **Where:** Safari on the Mac at 375, 768 and 1280 px; the iPhone; an iPad, whole and
  in half.
- **What:** going back finds the same place in a list; the bottom bar gives way to the
  keyboard and stands right above the home indicator; checkboxes and radios when
  ticked; a tap on the tab that is open; large system text; the words and motion of
  sign-in; the notice when the network goes and comes back.
- Fix what is wrong in Core, one fault to a pull request, as far as the files are free.
  Motion after loading and in the administration is being done on `feat/loading-motion`
  and `feat/admin-motion`: leave it out.

**Result:** a table of what is right, wrong or not tested, in the first pull request, or
as a report for the maintainer if there is nothing to fix.

## 8. Uploads from the app (request 24)

In Core, branch `fix/app-uploads`. A test holds that a file is always sent as its raw
bytes, never as `FormData` or `Blob`. Where no progress arrives, the interface says
"Uploading" without a number. Try it in the app on the iPhone with a picture, a video and
a file above 100 MB, also when the app goes to the background on the way.

## 9. Comparing two drafts (request 19)

In Core, branch `fix/draft-compare`: `ConflictDialog.tsx` shows what differs, with a line
or two around it and how much was left out; one tap shows everything; the buttons are
always in view. Use the comparison by line of the history. Phone and computer, light and
dark, English and Chinese; it opens, closes and unfolds with the motion of Core's
`docs/design/motion.md`. The maintainer shows it to the owner before it is merged.
`feat/loading-motion` may change the same file a little; begin all the same, the maintainer
settles the overlap.

## 10. The engine's tests on macOS

Core's client packages run on Linux and Windows in CI, never on a Mac. On `main`:
`go test ./client/... ./cmd/... ./internal/osfile/...`, on the usual disk and once with the
temporary folder on a case-sensitive volume. Repair what fails with a failing test first,
in Core.

## 11. The desktop app's Mac side

**Waits for** the title bar to be merged in PetalBook-Desktop (`feat/title-bar`); the same
files. Then, one pull request each or a few together, tried on the Mac:

- one Full Screen item instead of two, with "Enter" and "Exit";
- Command and `=` zooms in without Shift;
- Settings (Command-comma) and New Page in the menus, Copy Image on a picture;
- suggestions for misspelled words;
- the view that shows when the app's inner part stopped: its height follows its text, and
  its colors, font and focus ring are the app's. No text shown to a person says "engine"
  or gives an error code; those are only in the copied report.

## After that

- **Sign-in** joins when Core has the shared views and the server has sign-in for
  apps.
- **An engine on the phone** is designed when task 3 has its numbers.
