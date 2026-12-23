#!/bin/sh
# What the write cache of a big sync and the number of files read at once cost: memory.sh [pages] [rounds], after build.sh.
# Core is not changed: the compiler gets changed copies of two files (-overlay).
set -eu
cd "$(dirname "$0")"
pages=${1:-10000}; rounds=${2:-5}
export GOWORK="$PWD/build/go.work"
core=$(go list -m -f '{{.Dir}}' petalbook.app/core)
out=build/memory; rm -rf $out; mkdir -p $out
for cache in 64 16 8; do for workers in all 2; do
  v=$cache-$workers; mkdir -p $out/$v
  sed "s/bigWriteCacheKiB = -65536/bigWriteCacheKiB = -$((cache * 1024))/" "$core/engine/index/index.go" > $out/$v/index.go
  grep -q "bigWriteCacheKiB = -$((cache * 1024))\$" $out/$v/index.go || { echo "the cache is not where it was" >&2; exit 1; }
  if [ $workers = all ]; then cp "$core/engine/index/sync.go" $out/$v/sync.go
  else sed "s/workers := runtime.GOMAXPROCS(0)/workers := min($workers, runtime.GOMAXPROCS(0))/" "$core/engine/index/sync.go" > $out/$v/sync.go
    grep -q "workers := min($workers," $out/$v/sync.go || { echo "the workers are not where they were" >&2; exit 1; }
  fi
  printf '{"Replace":{"%s":"%s","%s":"%s"}}' "$core/engine/index/index.go" "$PWD/$out/$v/index.go" "$core/engine/index/sync.go" "$PWD/$out/$v/sync.go" > $out/$v/overlay.json
  go build -overlay $out/$v/overlay.json -o $out/$v/index ./cmd/index
done; done
data=$(mktemp -d); trap 'rm -rf "$data"' EXIT
for _ in $(seq "$rounds"); do for v in 64-all 16-all 8-all 64-2 16-2 8-2; do
  $out/$v/index "$data" generate "$pages" >/dev/null
  $out/$v/index "$data" index "$pages" | sed "s/^{/{\"variant\":\"$v\",/" >> $out/results.jsonl
done; done
python3 - $out/results.jsonl <<'P'
import json, statistics, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
print("cache-files  more MB: median (min-max)   peak MB   seconds")
for v in dict.fromkeys(r["variant"] for r in rows):
    r = [x for x in rows if x["variant"] == v]; m = [x["moreMB"] for x in r]
    print(f'{v:12} {statistics.median(m):5.0f} ({min(m):.0f}-{max(m):.0f})   {statistics.median(x["peakMB"] for x in r):5.0f}   {statistics.median(x["ms"] for x in r)/1000:.2f}')
P
