# A Git library in Go, measured on the iPhone

[简体中文](engine-measurement.zh-CN.md)

**Fast enough on this phone. Whether it can be the engine is still open.** On the iPhone
measured, go-git is fast and small enough for daily work if the four things below are done
differently from how it does them. That is all the measurement shows. What an engine needs besides
is listed after them, and [other ways](#other-ways) are compared at the end.

1. **Commit with go-git, but with its option `SkipStatus`.** By default go-git first looks at
   all files: 62 to 779 ms. With the option it takes 8 to 52 ms. A commit written for this
   measurement saves 2 to 25 ms more (5 to 19 ms with the writes of point 2), so it is not needed.
2. **Write in one step, in the right order.** go-git writes the index and the branch in place.
   Ended at a random moment of a commit, that left 14 of 58 repositories damaged (on the
   Mac). With a new file and a rename, for the index, the branch and the pages of a
   merge, and with the new objects forced to the disk before the index and the branch name them,
   none of 60 was. The commit then takes 44 ms in the small space and 81 ms in the big one.
3. **An own walk for the history of a page.** go-git's took 19 s in the small space and was
   stopped after 60 s in the big one. The own walk took 0.3 s and 2.6 to 2.8 s.
   With pictures the times are about the same.
4. **An own merge base and an own push.** Fetching and merging 50 commits takes 0.38 s in the big
   space instead of 1.77 s, and 0.73 s with the writes of point 2. A push takes 0.1 to 0.4 s, for one commit or for 20;
   go-git's takes 5.5 s and 194 MB for 20 in the big space.

**Own code here can lose what people wrote, and ours did.** Five faults were found in
review, none by the measurements. All are corrected in the tool, each with a test that failed before:

- **Push after a conflict.** When a pull had stopped at a conflict, the own push threw the server's
  commits away. It must refuse unless the server's last commit is among its own ancestors, as go-git's does.
- **Text in the index.** The own merge wrote over text that was staged but not committed, which is
  just what a cut-off commit leaves. It must compare files, index and last commit first.
- **The merge base.** With a slow clock on one device, or with histories that crossed, the own search took
  an older commit than `git` does. The merge then brought back a change that somebody else had
  taken back, without a word. It now makes git's second pass. In 64 small histories, most of them random with wrong
  clocks, it takes the same commit as `git merge-base --all` wherever that names one, and stops in the
  others (none or several); with several, git would merge them first.
- **Text saved during a commit.** The own commit, go-git's `Add` and the own merge noted the size and time of a page after
  they had read or written it. A text saved in between was then never seen as a change, and the next
  pull wrote over it. In the maintainer's test that happened 25 times in 200. A commit now notes size and time
  before reading and compares them after; with go-git's `Add`, the page is staged again if it changed, and then
  always with `SkipStatus`. The merge reads nothing here: it takes size and time from the new file before that gets the
  page's name. So only a merge that writes in one step is protected; in place, a short gap is left.
- **A push without an answer.** An empty answer of the server counted as success. A push now counts only with
  `unpack ok` and `ok` for the branch. **go-git's own push has the same fault**: it takes an empty
  answer, or one that does not name the branch, for a success and moves `origin/main`.
  One gap is left: `ng <branch> ok`, a refusal with "ok" as its reason, is read as success, because go-git keeps only the reason.

**Saving, committing and pulling must share one lock.** The checks above do not replace it: a text saved
between the merge's check of a page and its writing is still lost. If the app is ended between
go-git's first `Add` and its repetition, or a commit gives up because the page kept changing, the index holds the wrong time; the engine must then compare contents,
not times. The tool has no such lock.

**The phone's times were taken without any of these corrections.** What some of them cost is
[measured on the Mac](#on-the-mac-only).

**What an engine still has to do**, none of which was made here:

- **Merge.** go-git only moves a branch forward. The merge used here takes whole files: a
  page changed on both sides stops it, and so does one with changes that are not committed.
  It does not follow renames, and it and the own commit stop at a symbolic link. It also
  stops where the server made a folder of a page, with a message that wrongly speaks of
  changes that are not committed. Where histories crossed and several merge bases are left, it stops.
- **Recover.** Work that was cut off leaves the repository readable but half done: pages
  changed and not committed, or in the index with the branch not moved, and `tmp_*` files.
  The engine must find that at the next start and finish or undo it; until then
  a pull that touches such a page stops. After a merge that was cut
  off, pages of the server look like changes of the user.
- **Survive a loss of power.** go-git forces nothing to the disk. The tool forces the
  objects, the index and the branch of a commit, but not the packs a fetch brings, the pages a merge
  writes, or the folders' own entries. A branch could then name a commit that is not
  there, and the repository would not open. Nothing of this was tested.
- **Large files.** Many pictures of 2 MB are no problem. One large file is held in memory
  more than three times over (on the Mac, below).
- **Do without a partial clone.** go-git has none: every picture comes to the phone,
  and is there twice, in the repository and as a file. Depth 1 was hardly faster.
- **Pack the repository from time to time.** Each commit leaves its objects as loose files, and each
  fetch a pack. Core has `git` tidy that up (`Maintain` in `engine/gitstore`); on a phone the engine must do it itself.
  Neither how fast it grows nor what packing costs with go-git was measured.
- **Renames in the history.** The walk ends where the page got its name, as `git log` does
  without `--follow`. What following costs was not measured.

Not tried, and needed first: an older phone and the internet. See [Not covered](#not-covered).

Device: iPhone 18 Pro Max (12 GB of memory). iOS: 27.2.1. Release build. go-git 5.19.5.
Tool: [`tools/engine-measurement/`](../tools/engine-measurement/). It is not in the app.

## On the iPhone

The spaces are made up. None has a merge in its history.

| Space | Pages | Commits | Pictures of 2 MB | Repository on the server | Runs, ways compared |
|---|---|---|---|---|---|
| Small | 1,000 | 2,000 | – | 4 MB | 5 |
| Big | 10,000 | 20,000 | – | 35 MB | 5 |
| Small with pictures | 1,000 | 2,000 | 200 | 404 MB | 3, not the 5 of the plan |
| Big with pictures | 10,000 | 20,000 | 200 | 435 MB | 3, not the 5 of the plan |

Median time, and the most memory of all runs. Memory is that of the whole test app, which
holds 15 to 33 MB before an operation begins.

### The recommended way

One-step writes, objects forced to the disk. 3 runs each; the spaces with pictures were not run this way.
All rows are from before the corrections named above; the merge compared the files with the index only.

| Operation | Small | Big |
|---|---|---|
| Commit one page, go-git with `SkipStatus` | 44 ms, 24 MB | 81 ms, 37 MB |
| The same, own commit | 39 ms, 23 MB | 62 ms, 46 MB |
| History of one page, own walk | 0.31 s, 28 MB | 2.59 s, 98 MB |
| Fetch and merge 50 commits, own merge base | 0.45 s, 28 MB | 0.73 s, 51 MB |
| Push one commit, own | 0.11 s, 22 MB | 0.14 s, 36 MB |
| Push 20 commits, own | 0.36 s, 24 MB | 0.21 s, 39 MB |
| Push 20 commits, go-git, to compare | 0.70 s, 37 MB | 5.47 s, 194 MB |
| **All in a row**: commit, fetch and merge, push, 20 commits, push | 1.86 s, 35 MB | 2.51 s, 60 MB |

In the row, the middle one of 63 commits took 48 ms in the small space and 61 ms in the big one.

### The ways compared

Measured first. Everything here writes in place, as go-git does, and forces nothing to
the disk: these times are for choosing, not for planning. The build was an earlier one: its merge
did not look for changes that are not committed at all, its push could send one commit only, and
its history did not see a change of mode alone.

| Operation | Small | Big | Small with pictures | Big with pictures |
|---|---|---|---|---|
| First clone | 0.67 s, 36 MB | 6.67 s, 258 MB | 5.58 s, 280 MB | 11.20 s, 369 MB |
| First clone, depth 1 | 0.63 s, 28 MB | 6.01 s, 123 MB | 5.53 s, 269 MB | 10.74 s, 334 MB |
| Open the space | 2 ms, 20 MB | 11 ms, 36 MB | 3 ms, 21 MB | 11 ms, 41 MB |
| State of the files after one change, go-git | 56 ms, 22 MB | 692 ms, 50 MB | 68 ms, 23 MB | 728 ms, 54 MB |
| Nearly the same, own (no ignore rules, no change of mode) | 34 ms, 22 MB | 373 ms, 44 MB | 41 ms, 23 MB | 398 ms, 47 MB |
| Commit one page, go-git | 62 ms, 25 MB | 720 ms, 52 MB | 73 ms, 25 MB | 779 ms, 56 MB |
| The same, go-git with `SkipStatus` | 8 ms, 24 MB | 52 ms, 39 MB | 8 ms, 24 MB | 50 ms, 42 MB |
| The same, own commit | 5 ms, 24 MB | 27 ms, 45 MB | 6 ms, 24 MB | 26 ms, 49 MB |
| History of one page, go-git | 19.2 s, 34 MB | stopped after 60 s | 20.6 s, 37 MB | stopped after 60 s |
| The same, own walk | 0.33 s, 28 MB | 2.80 s, 100 MB | 0.34 s, 29 MB | 3.03 s, 107 MB |
| Fetch and merge 50 commits, merge base of go-git | 0.24 s, 27 MB | 1.77 s, 66 MB | 0.31 s, 28 MB | 1.84 s, 68 MB |
| The same, own merge base | 0.11 s, 27 MB | 0.38 s, 49 MB | 0.14 s, 28 MB | 0.38 s, 55 MB |
| Push one commit, go-git | 0.59 s, 38 MB | 5.76 s, 198 MB | 0.66 s, 40 MB | 6.22 s, 206 MB |
| The same, own | 0.05 s, 24 MB | 0.08 s, 37 MB | 0.06 s, 25 MB | 0.07 s, 41 MB |

- go-git's history was tried once in each big space, and stopped. In the two small ones it
  found 11 versions of the page; the own walk found 11 in all four, and so does `git`.
  Nearly three seconds in a space with 20,000 commits is still a wait: the list should
  fill as it is found, or be kept.
- The merge is own code in every row, with nothing changed on both sides.
- **Clone, fetch and push times hold only for this network**: a Mac nearby, over the phone's
  hotspot, without `https` and sign-in. The two tables were measured at different times, so the
  difference in fetching and pushing between them says little.
- The phone got warm in the first series: after each of the four spaces, one after the other, iOS
  reported the heat levels 0, 1, 1 and 2 (of 0 to 3). The later ones may be a little slow. In the
  second series it was 0.
- **`git fsck --full` on the Mac found no error in any repository copied back**: the four of the first
  series, which had writes in place and go-git's push, and the small one of the recommended
  way. The big one of the recommended way was not copied back, as that took too long; what it had
  pushed was on the server, and `git fsck` found no error there.

### Paused and ended, on the iPhone

In the small space, one-step writes, with the app doing one commit or pull after the other. The
build was an earlier one: its commits were the own ones, not go-git's with `SkipStatus`, and
its merge and push lacked the corrections.

| | Times | Afterwards |
|---|---|---|
| Commits, app left for about 40 s | 1 | iOS stopped it: 5 commits in that time, about 25 in each second before. It went on by itself. Repository in order, `git fsck` too |
| Pulls, app left for about 25 s | 1 | It stopped and went on. No failed fetch. In order; `git fsck` not run |
| Commits, app ended (`SIGKILL`) | 1 | Opens; the page changed but not committed, one temporary file. `git fsck` found no error |
| Pulls, app ended (`SIGKILL`) | 2 | Opens; its own commit there, the merge not begun in the files. `git fsck` after the second found no error |

So few cases show that it can go well, not that it always does. iOS did not end the app
by itself, and a pause longer than 40 s was not tried.

**Size:** the library adds 9.7 MB to the app, 3.9 MB when compressed. Measured on an
unsigned Release build for the device, with and without it.

## On the Mac only

**Ended in the middle.** A process was ended (`SIGKILL`) 60 times for each row, at a random moment
after a commit or a pull began, in the small space. The commits are go-git's with `SkipStatus`.

| | Ended in the engine | Damaged | In the index, branch not moved | Pages written, not committed | Nothing half done | Left a temporary file |
|---|---|---|---|---|---|---|
| Commit, in place | 58 | **14** | 31 | 13 | 0 | 8 |
| Commit, in one step | 60 | **0** | 43 | 16 | 1 | 12 |
| Pull, in place | 30 | **0** | 0 | 2 | 28 | 7 |
| Pull, in one step | 49 | **0** | 0 | 10 | 39 | 7 |

- Damaged: half an index after a commit. In the series before, with the same commit and the merge
  still without its second check, 12 of 53 and 0 of 60 commits were damaged, and 3 of 37 and 0 of 42 pulls:
  half a page each.
- The other ends (2, 0, 30 and 11) fell into the test's own steps, such as copying the repository
  for the next pull, and are not counted. One of those in each row for pulls lacked
  objects, and in the series before two did not open. The test was removing or making its
  copy then, which is the likely cause; the log cannot prove it.
- These ends were made before the last three corrections named at the top (merge base, size and time, answer to a push), and not repeated.
- The pages are compared with what the server sent, and the rest is read with the
  tool's own check, not with `git`. That one-step commits, merges and pushes are right when
  nothing interrupts them was checked with `git fsck` and `git status`.
- With the own commit instead of go-git's: 14 of 54 damaged in place, none of 59 in one step.
- In an earlier series, with an earlier build and the own commit, 13 of 56 were damaged in place and none of
  57 in one step. Two damaged repositories were left out there as the test's own: half an
  index, which came from the engine's commit on that copy and is counted since, and one that did not open,
  again most likely a half-made copy.

**What the first two corrections cost.** On this Mac, which had other work, with one-step writes, median of 15
runs, each twice:

| | Small, before | Small, after | Big, before | Big, after |
|---|---|---|---|---|
| In the merge, the check for changes alone | 1.1 and 2.1 ms | 7.6 and 5.5 ms | 7.8 and 5.5 ms | 8.4 and 8.4 ms |
| Fetch and merge 50 commits | 375 and 231 ms | 348 and 316 ms | 679 and 680 ms | 470 and 554 ms |
| Push one commit | 125 and 38 ms | 105 and 102 ms | 110 and 85 ms | 67 and 66 ms |
| Push 20 commits | 153 and 53 ms | 121 and 145 ms | 116 and 111 ms | 85 and 102 ms |

The check in the merge costs 1 to 6 ms more. The push only compares one more value for each commit it
looks at anyway. In the whole times the difference is lost in what else the Mac was doing, so they
show no more than that neither became much slower. On the phone it was not measured.

The search for the merge base alone, 50 commits behind, median of 15, each twice, took 3.7 and 5.6 ms before
git's second pass and 6.1 and 5.2 ms with it in the small space, 4.1 and 3.7 ms and 3.9 and 3.6 ms in the big one. So no
difference can be seen where the history has no crossings. What noting size and time and reading the
server's answer cost was not measured; it is two more looks at one file, and no more traffic.

**Memory and the size of files.** Made-up files, go-git, clones made twice (`TestLarge`):

| Files | Together | Most memory, clone | Most memory, adding it |
|---|---|---|---|
| 100 of 2 MB | 200 MB | 250 MB | – |
| 200 of 2 MB | 400 MB | 258 MB | – |
| 400 of 2 MB | 800 MB | 262 MB | – |
| 1 of 50 MB | 50 MB | 169 MB | 210 MB |
| 1 of 150 MB | 150 MB | 495 MB | 696 MB |

So a clone does not hold all attachments in memory, which fits the phone's numbers, but it
does hold a single file, more than three times over. The two rows of one file were run
alone: in one run with the others, memory still held from those raised them to 299 and 297 MB for 50 MB, and
gave 484 and 597 MB for 150 MB. On the phone no file larger than 2 MB was tried, and no
commit of an attachment.

**Clones of depth 1.** Commit and push work. go-git's merge base fails there ("object
not found"), the own one works and gives the same files as `git`; after that merge go-git's push
fails and the own one works.

**History with merges.** In a small test repository the own walk listed the same versions as
`git log`, go-git's did not.

**Space on disk.** The small space with pictures takes 0.8 GB, the big one 0.9 GB: about
twice the repository.

## Other ways

Nothing here was tried or measured. What is said of Core is from its design
([apps.md §9.4](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md),
[server-spaces-offline.md §1 and §8](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/milestones/server-spaces-offline.md));
what is said of libgit2 is general knowledge of it, to be checked before it is chosen.

| | go-git, with own code | libgit2 | No Git on the phone: `/changes` and `/apply` |
|---|---|---|---|
| What it is | A library in Go, like Core's engine | A library in C, called from Go through cgo or from Swift | The phone gets files from the server and sends files back |
| Read | Fetch | Fetch | `GET /api/app/spaces/{space}/changes?since=<commit>`: the files that differ. Reserved in the design, not built |
| Write | Push | Push | `POST /api/app/spaces/{space}/apply`: the changed files on top of a commit the server knows. Core has the engine's side (`Space.Apply`) and the device's (`client/copies`) |
| Merge | Own code, whole files only; five faults so far | Has a merge base and a three-way merge of its own | Core's `engine/merge`, on the phone and on the server: by page id, part by part, with a conflict copy. It knows no Git |
| Whose rules a write passes | A push goes past the server's checks, which is why Core's design does not take pushes from devices | The same | The same as a save on the web |
| History of a page without a connection | Yes, with an own walk | Yes; how fast is not known | No; the server's when there is a connection |
| Pictures | All of them, twice | Probably the same: no partial clone known | Only those asked for |
| Works for a space without a server | Yes | Yes | No |
| Still to do | The list at the top | Build it for iOS, look at its licence, measure it | Build `/changes`, and the server's side of `/apply` (PetalBook-Server has no such route yet); keep files and the last common commit on the phone |

**The maintainer's direction**, which is not a result of this measurement:

- **Spaces of a server** take the last way: files through `/changes` and `/apply`, merged with
  what Core has. No Git on the phone for them.
- **Git stays for local spaces and personal repositories only.** Before that, Core's `gitstore` tests have to pass
  with go-git behind the same interface. They have not been run on it yet.

What this measurement adds to that: spaces of a server would then need no own push, merge or
merge base, where four of the five faults were. Personal repositories still need all three, and
local spaces the commit, the writes in one step and the walk for the history.

## Not covered

- **iOS ending the app by itself**, for memory or after a long pause, and pauses in the big spaces: not tested.
- **On the phone, pausing or ending the app during go-git's commit with `SkipStatus`**, and the push and
  merge with their corrections: not tested. No phone ran the tool as it is now.
- **Loss of power:** not tested, see above.
- **A full disk:** not tested. Whether a write that finds no room leaves the repository in order is not known.
- **Low Power Mode:** not tested. iOS slows the phone down in it, so times will be longer.
- **The recommended way in the spaces with pictures:** not run. **In the others:** 3 runs, not 5.
- **Older phones:** this is a new and fast one, with 12 GB of memory; iOS let the app
  use about 3.5 GB. iOS 18 also runs on phones with 3 GB, where both time and the
  memory allowed are worse. By how much cannot be told from one phone. The clones, with up
  to 369 MB, are the first thing to try there.
- **Slow or broken connections, `https`, signing in, a clone that stops halfway:** not tested.
- **Conflicts, renames, and real spaces**, with merges and long use: not tested.
- **Battery:** not measured.

## Again

In `tools/engine-measurement/`, with Go and Xcode:

```sh
go run ./generate -out <folder outside this repository> -space small,big,small-images,big-images
go run ./server -repos <that folder> -results <folder>
./build-ios.sh
```

Then build `App/EngineTest.xcodeproj` and start it with `-space small`. For a real phone copy
`App/Config/Local.example.xcconfig` to `Local.xcconfig`, fill it in, and give the server
`-network`: it has no sign-in, so only on a network you trust, and stop it afterwards.
`./fsck.sh` checks what the phone wrote, `./size.sh` the size, and
`KILLS=60 go test -count=1 -v -run 'TestKilled$' ./engine` the ends in the middle, and
`LARGE=1 go test -count=1 -v -run TestLarge ./engine` the memory for large files. The
recommended way is `-atomic YES -runs 3 -ops clone,commit-skipstatus-atomic,commit-direct-atomic,history-walk,pull-merge-fast-atomic,push-direct,push-direct-several,push-several,whole`,
the pauses `-mode suspend-commit` or `suspend-pull`; the first now uses go-git's commit with
`SkipStatus`, so it does not repeat the runs above exactly. `OPS=push-direct go test -count=1 -v -run TestCost ./engine`
times operations on the Mac. `go test ./engine` runs the tests for the faults
named at the top. The raw results are not in the repository.
