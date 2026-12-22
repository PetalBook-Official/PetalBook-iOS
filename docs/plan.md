# The next work

[简体中文](plan.zh-CN.md)

How the app is to behave is in [`shell.md`](shell.md), the working rules are in
[`CONTRIBUTING.md`](../CONTRIBUTING.md). Tasks 1 to 4 do not depend on each other:
begin with 1, and take another one while something builds or runs. Each gets its own
branch from `main` and its own pull request.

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

## After that

- **Sign-in** joins when Core has the shared views and the server has sign-in for
  apps.
- **Signed updates of the interface** come before the first App Store version.
- **An engine on the phone** is designed when task 3 has its numbers.
