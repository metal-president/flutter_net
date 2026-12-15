# net_image benchmarks

Benchmarks of `net_image`:

- The BlurHash: decoding a string to the pixels of a placeholder, and
  encoding pixels to a string. Times are medians of repeated runs.
- The time to show 12 images from the disk cache after a restart of the
  app (see "Images after a restart").

Decoding a BlurHash happens in the first frame of a `NetImage` with a
`blurHash`, so it has a limit: 1 ms for a string decoded to 32 × 32
pixels. A result over the limit is marked.

Numbers to publish come from a profile build (AOT, as in a release build)
on a mid-range Android phone, and an iPhone if possible, never from
`dart run` (JIT).

## On a phone

```sh
flutter run --profile
```

Tap Run. The results are shown, can be copied as JSON, and are printed as
JSON to the log, on one line.

To measure the BlurHash for the README of `net_image`:

1. Prepare the phone as for the benchmarks of `net_cache` (see the
   benchmark README of `net_cache`).
2. Start the app with its log kept: `flutter run --profile -d <id> | tee
   phone.log`.
3. Tap Run three times, with Quick off.
4. Each run printed its results to the log as one line of JSON, from `{`
   to `}`: copy each one into a file (`phone-run1.json` and so on), or copy
   it with the button of the app after each run. The README gives the
   median of the 3 runs:

   ```sh
   dart run ../../net_cache/benchmark/bin/compare.dart --out phone.json \
       phone-run1.json phone-run2.json phone-run3.json
   ```

## On the command line

```sh
dart build cli -t bin/benchmark.dart -o build/cli
build/cli/bundle/bin/benchmark --json run1.json      # --quick for a fast check
```

## Images after a restart

The app shows 12 `NetImage`s of 341 × 256 in a grid, without a fade, from
a `NetCache` with a `DiskStore` (and its default memory layer) and a fake
network, and measures how long they take to show. Each run is a new
process of the app: first runs in an empty store, from the network, the
last of which leaves the store filled; then runs after a restart, which
read every image from the disk (a request to the network fails them).
The files are in the memory of the system, as when an app starts again
soon. The window of the app (1280 × 720) shows part of the grid; each
image is laid out, decoded and painted all the same.

The pictures are JPEGs that the benchmark makes itself, the same bytes on
every machine (`lib/pictures.dart`): 12 small images of 341 × 256 (about
33 KB each), and 12 photos of 1600 × 1200 (about 550 KB each, scaled down
to be shown).

The results, in milliseconds from the first build of the grid, each the
median over the runs:

- For reference, from the network, shown: until the end of the frame
  after the 12th image showed (its `onLoad`), in an empty store. The end
  of a frame is when the app finished it; drawing it on the screen comes
  after. The cache stores the bodies meanwhile, and that frame may wait
  for this work or not, from run to run: no slowdown warning is given for
  it. The first fetches of `net_cache` have their own benchmarks.
- After a restart, shown: the same, with every image read from the store.
- After a restart, net_cache: from the first call of the cache to its
  store (when the store starts to open) to the end of the 12th body read
  from it. A store that wraps the `DiskStore` notes these times; it adds
  a step to each call of the store. It is time on the clock, while the
  app also builds its first frame and decodes the first images, so it is
  longer than the work of net_cache alone.
- After a restart, the end of the last body read, and the last image
  decoded (the 12th `onLoad`). The images are decoded while other bodies
  are still read: the time between the two is what decoding and showing
  add after the last read.

It runs on Linux, with a desktop app built in profile mode. The Linux
folder of the app is made by `flutter create`, and not kept in the
repository:

```sh
flutter create --no-pub --platforms=linux \
    --project-name net_image_benchmark --org io.github.metalpresident \
    /tmp/net_image_benchmark_linux
cp -r /tmp/net_image_benchmark_linux/linux .
flutter build linux --profile
dart run bin/restart.dart \
    --app build/linux/x64/profile/bundle/net_image_benchmark \
    --json restart.json      # --runs <n> (15 by default), --quick
```

On a machine without a display, run the last command under a virtual
display: `xvfb-run -a -s "-screen 0 1280x1024x24" dart run ...`. The
results are in the JSON format of the other benchmarks, so that
`bin/compare.dart` of the `net_cache` benchmarks reads them.

The benchmark workflow runs it on changes to `net_image` or `net_cache`,
and compares the results with the latest run on `main`, as for the
benchmarks of `net_cache`.
