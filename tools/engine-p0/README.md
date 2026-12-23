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

`device.sh` measures, starts the app ten times with and ten times without the library, and ends it 20 times in the middle
of saving. It has not run yet. By hand afterwards: "Sleep and wake" in the app. Every result is a line in
`build/device/results.jsonl`; `each` holds the single saves.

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
