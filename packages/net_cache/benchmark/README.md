# net_cache benchmarks

Benchmarks of `net_cache`. The disk store: loading the index (time, the
longest slice of work, the longest pause of the event loop, memory per
entry), metadata lookups next to a `Map` with the same keys, scans of every
entry, hits read from disk, the first hit after a restart, writes,
removals, eviction and compaction. First fetches through the cache and the
proxy (see "On the command line"). Times are medians of repeated
measurements.

The first hit after a restart is that of a new cache, without a memory
layer, on a store that was closed and holds only the entry asked for, of
50 KB, 500 KB or 5 MB: measured with the opening of the store, which the
hit starts (its directory, its lock and its index), and, alternately,
once the store is open. Its files are in the memory of the system, as when
an app starts again soon. A larger index takes longer to open: see the
loads of an index.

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
long lines of the log. In the app, the loads of an index and the first
hits after a restart run in the app's own process, where the code ran
before: they measure the store, not the start of a process.

### Measuring for the README

The phone columns of the tables in the README of `net_cache` come from a
Galaxy A53 5G and an iPhone SE (3rd generation), two phones of the same
class (the iPhone column came from an iPhone 17 until 0.2.0), each the
median of 3 runs of a profile build:

1. Check out the commit to measure, and run `flutter pub get` at the root
   of the repository.
2. Prepare the phone: charged, with power saving off, no other app open,
   and cool (not right after a fast charge or a long run). Keep its screen
   on during a run.
3. In this directory, start the app on the phone with its log kept:

   ```sh
   flutter devices                         # the id of the phone
   flutter run --profile -d <id> | tee a53.log
   ```

   On an iPhone, the first build needs a development team: open
   `ios/Runner.xcworkspace` in Xcode, and choose the team in Signing &
   Capabilities of the Runner target.

   Once the app is open, leave the phone idle for a few minutes before the
   first run. For 0.2.1, a first set of runs on the Galaxy A53 5G started
   right after the install, and the first results of its first run were
   much slower (an index of 1,000 entries loaded in 60 ms, against 11 and
   10 ms in the next runs); the 3 runs were done again once the phone had
   been idle for 3 minutes, and the README has those. A first run can
   still be slower at its start after such a wait.
4. Tap Run with Quick off, and wait for the results (several minutes; the
   button shows the step that runs). Tap Run twice more, for 3 runs, then
   stop with `q`. In case the log loses a part of a run (step 5), copy
   each run with the copy button of the app when it ends, and paste it
   into a file on the computer before the next run: the app keeps only
   the last run.
5. Write each run of the log to a JSON file, and combine the runs (each
   result is the median of the 3; the table is printed):

   ```sh
   dart run bin/join_json.dart a53.log a53-run
   dart run bin/compare.dart --out a53.json \
       a53-run1.json a53-run2.json a53-run3.json
   ```

   When a part of the log is missing or lost characters, `join_json.dart`
   says so and leaves that run out; it numbers the files by the runs it
   kept. Give the copy of that run from step 4 to `compare.dart` with
   the others, or do the runs again.
6. Do the same on the other phone. The tables of the README are written
   from the combined files; keep the files of the runs with them.

## On the command line

```sh
mkdir -p build
dart compile exe bin/benchmark.dart -o build/benchmark
build/benchmark --json run1.json      # --quick for a fast check
```

Each load of an index, and each first hit after a restart, runs in a new
process, so that nothing is loaded or warm beforehand.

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
