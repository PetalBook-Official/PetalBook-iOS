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
([`packaged-web.md`](packaged-web.md)); the bar at the bottom; Core's keyboard fixes are
right on the iPhone, and Core's `main` has them together with the web's bottom bar.

## 1. The navigation: the rest

The bar is in ([`shell-navigation.md`](shell-navigation.md)).

- **First:** after the merge with the keyboard tests, build once and run the unit and
  interface tests; the conflict was settled on a machine without Xcode.
- What was not tested: the swipe back with a finger; Split View; an iPad upright at full
  width and in light; the smallest and the largest iPad; a floating and a hardware
  keyboard; an iPhone on its side; VoiceOver; Reduce Motion.
- An iPhone on its side is wider than 768 pt and gets the web's sidebar. Show it in a
  recording; the owner decides.

## 2. What the navigation asks of Core (requests 25, 27, 28 and 29)

In Core, one pull request for each request, with the contract in `docs/design/apps.md` §7
where it changes. Tried in the app on the iPhone and the iPad.

- **25, the back button, first:** until it is there a phone shows no way back.
- 27, the place and the page stay when a window changes its width.
- 28, the safe areas; afterwards the page fills the whole window.
- 29, language and theme for the bar, the system's text size, no second fade after a
  swipe back, one way to close Settings, and the slots of overlays.

**Waits for** `feat/loading-motion` in Core, which changes the same top bar and dialogs.
26 is done: build the app from Core's `main`; the branches `ui/bottom-bar` and
`fix/phone-editor` are merged and no longer used.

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

Two things about downloads that wait to be kept: when the app is ended, nobody clears their
temporary folders; and after signing out, those of the account before are still offered to
whoever is there now. Signing out should drop them.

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
