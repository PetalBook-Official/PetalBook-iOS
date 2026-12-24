# Trial: the engine on a phone, without Git

Thrown away afterwards; nothing here goes into the app. Core's page format and index, with its SQLite, as a C library
(`c-archive` in an `xcframework`) in a minimal app. A save is made the way the engine makes one: a journal record, a new
file, a rename, the folder, each flushed to the disk itself, then the index. All pages are made up.

```bash
./build.sh <path to PetalBook-Core>   # build/EngineP0.xcframework
./size.sh                             # what it adds to the app
GOWORK=$PWD/build/go.work go run ./cmd/host       # on the Mac, with 20 kills
GOWORK=$PWD/build/go.work go run ./cmd/gitcalls   # which git commands each operation starts
./memory.sh                           # on the Mac: the index's memory with a smaller cache and fewer files at once
./device.sh <iPhone>                  # on a phone; needs a team and profiles for two identifiers, registers nothing
```

`device.sh` measures three times with the phone's limits (`filestore.PhoneIndex`) and three times without, starts the app
ten times with and ten times without the library, and ends it 20 times in the middle of saving. A wildcard profile is
enough to sign both apps. By hand afterwards: "Sleep and wake" in the app. Every result is a line in
`build/device/results.jsonl`; `each` holds the single saves.

## On an iPhone 18 Pro Max

2026-12-24, iOS 27.2.1, Core 25e59ea1, on the cable, charging, never warm (thermal state nominal throughout). Three
rounds, taken in turn; the three values, or their range.

| | 1,000 pages, phone limits | 1,000, no limits | 10,000 pages, phone limits | 10,000, no limits |
|---|---|---|---|---|
| First index | 0.40-0.41 s | 0.35-0.36 s | 4.3, 4.3, 4.4 s | 3.6, 3.6, 3.7 s |
| More memory for it | 18-20 MB | 21-22 MB | **31, 32, 32 MB** | 80, 82, 83 MB |
| Most memory of the app | 43-45 MB | 46-47 MB | 75 MB | 125-128 MB |
| Open and count | 1 ms | 1 ms | 1.1-1.2 ms | 1.0-1.1 ms |
| Search, median (longest) | 0.5-0.6 (1.6) ms | 0.6-0.7 (1.5) ms | 4.2-4.7 (8.8) ms | 4.2-4.5 (8.8) ms |
| 50 saves, median (longest) | 7-14 (45) ms | 9-14 (30) ms | 9-15 (20) ms | 14-15 (23) ms |
| Saves during the index, median (longest) | 18-20 (28) ms | 23-27 (35) ms | 20-24 (**50**) ms | 31-33 (53) ms |

- 20 kills in the middle of saving: 4,979 saves had been answered, none was lost, and the check found no problem.
- 10 kills in the middle of the first index of 10,000 pages, 0.2 to 3.4 s after the start of the app was asked for:
  every time, opening the space again finished the index by itself, with all 10,000 pages, and it found the same as an
  index made in one go (every path, words in the bodies, a tag, 104 titles). Five were in the index as opening makes it,
  which keeps what it has every 5 seconds: nothing was there yet, and it began again (3.8-5.2 s). Five were in a sync in
  short parts: 136 to 8,368 pages were there, and the rest took 1.3-3.7 s.
- 81 seconds behind another app while saving: it went on saving afterwards, no problem found. The
  same with the phone locked by hand for 48 seconds.
- First view after the start of the process, median of ten: 76 ms with the library, 74 ms without; the index is ready at
  79 ms.
- The page and its scheme: 86,038 bytes there and back unchanged in 24-26 ms.
- `git init` is refused, as meant.

What this does not show: each round ran 1,000 and then 10,000 pages in one process, so the memory before the larger
index already holds what the smaller one left; "open" is with the files still in the system's cache, not after a restart
of the phone; a kill is not a loss of power; one recent phone, not an old one.

## On a Mac

10,000 pages indexed on a Mac (M4 Pro), medians of five rounds, more memory than before the sync:

| Write cache of a big sync | Files read at once | More memory (range) | Time |
|---|---|---|---|
| 64 MB (now) | one per core (now) | 105 MB (84-125) | 1.8 s |
| 16 MB | one per core | 86 MB (81-111) | 1.9 s |
| 8 MB | one per core | 74 MB (52-89) | 1.9 s |
| 64 MB | 2 | 72 MB (71-73) | 2.7 s |
| 16 MB | 2 | 45 MB (45-45) | 2.8 s |
| 8 MB | 2 | 35 MB (34-36) | 2.8 s |

Limits: `start` counts from the start of the process, so compare `viewMs` with and without the library, and `readyMs`
with `viewMs`. A kill is not a loss of power.
