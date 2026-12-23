# Trial: the engine on a phone, without Git

Thrown away afterwards; nothing here goes into the app. Core's page format and index, with its SQLite, as a C library
(`c-archive` in an `xcframework`) in a minimal app. A save is made the way the engine makes one: a journal record, a new
file, a rename, the folder, each flushed to the disk itself, then the index. All pages are made up.

```bash
./build.sh <path to PetalBook-Core>   # build/EngineP0.xcframework
./size.sh                             # what it adds to the app
GOWORK=$PWD/build/go.work go run ./cmd/host       # on the Mac, with 20 kills
GOWORK=$PWD/build/go.work go run ./cmd/gitcalls   # which git commands each operation starts
./device.sh <iPhone>                  # on a phone, with a team in App/Local.xcconfig
```

`device.sh` measures, starts the app ten times with and ten times without the library, and ends it 20 times in the middle
of saving. It has not run yet. By hand afterwards: "Sleep and wake" in the app. Every result is a line in
`build/device/results.jsonl`; `each` holds the single saves.

Limits: `start` counts from the start of the process, so compare `viewMs` with and without the library, and `readyMs`
with `viewMs`. A kill is not a loss of power.
