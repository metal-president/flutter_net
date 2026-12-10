# net_cache benchmarks

Benchmarks of `net_cache`. The disk store: loading the index (time, the
longest slice of work, the longest pause of the event loop, memory per
entry), metadata lookups next to a `Map` with the same keys, scans of every
entry, hits read from disk, writes, removals, eviction and compaction.
First fetches through the cache and the proxy (see "On the command
line"). Times are medians of repeated measurements.

Two kinds of results have limits, and a result over its limit is marked
(and gives a warning in CI):

- The slices of the cache's own work, between two returns to the event
  loop, while the index loads, entries are evicted, the index is
  compacted, a URL is removed, the authorized responses are cleared or a
  body of 5 MB that arrived in one chunk is stored:
  their 99th percentile, over the repetitions of the operation in a run
  (the longest of fewer than 100 slices), may take 2 ms on a desktop or
  server, 8 ms on a phone. The cache reports each slice of its sliced
  loops to the benchmark through an internal hook.
- The memory of the index: 500 bytes per entry.

Other results are shown for reference, without a limit and without
slowdown warnings in CI:

- The slices of `entries()`: it builds every entry in memory at once, so
  the garbage collection of the VM can run inside its slices.
- The longest slice of all the repetitions, and the longest pause of the
  event loop (the longest gap between the ticks of a 1 ms timer). A slice
  timed by a stopwatch also contains the garbage collection that ran
  inside it, and so does a pause; a collection takes several milliseconds
  at a time on a phone whatever the cache does.

Numbers to publish come from a profile build (AOT, as in a release build)
on a mid-range Android phone, and an iPhone if possible, never from
`dart run` (JIT).

## On a phone

```sh
flutter run --profile
```

Tap Run. The results are shown, can be copied as JSON, and are printed as
JSON to the log, in numbered parts (`JSON 1/5 ...`) to join: Android cuts
long lines of the log.

## On the command line

```sh
mkdir -p build
dart compile exe bin/benchmark.dart -o build/benchmark
build/benchmark --json run1.json      # --quick for a fast check
```

Each load of an index runs in a new process, so that nothing is loaded or
warm beforehand.

The command line tool also measures first fetches through `NetCache` with
a `DiskStore`, from a local origin server:

- One body of 26 KB.
- 12 bodies of 26 KB at once, until the last response ends. For
  reference, also with a client of `package:http` and no cache, with the
  same 6 connections for a host, and the first as a multiple of the
  second.
- A body of 5 MB. A response ends before its body is stored: the 12
  bodies and the body of 5 MB are also measured until they are stored.
- The slices of the store of a body of 5 MB that arrives in one chunk
  (repeated until there are 100 slices, for the percentile).
- Through `NetCacheProxy`, the time to the first byte of a video of 20 MB
  that is not stored, requested with `Range: bytes=0-`, also when its
  first chunk has 5 MB (as when bytes piled up in the socket while the
  app was busy; that body comes from a client of the cache in the same
  process).

The origin server and the client of the proxy run in other processes of
the tool, since in the isolate of the cache they would share its event
loop. These times depend on the speed of file operations and of the
loopback connection; the JSON results name the system they ran on.
`--network-only` runs only these.

`bin/compare.dart` combines repeated runs (the median of each result) and
compares them with a previous run, under a line that names the system the
results were measured on, as the first run file records it (results of
different systems are not comparable); the benchmark workflow uses it:

```sh
dart run bin/compare.dart --out results.json \
    --previous previous.json run1.json run2.json run3.json
```
