# net_image benchmarks

Benchmarks of the BlurHash of `net_image`: decoding a string to the pixels
of a placeholder, and encoding pixels to a string. Times are medians of
repeated runs.

Decoding happens in the first frame of a `NetImage` with a `blurHash`, so
it has a limit: 1 ms for a string decoded to 32 × 32 pixels. A result over
the limit is marked.

Numbers to publish come from a profile build (AOT, as in a release build)
on a mid-range Android phone, and an iPhone if possible, never from
`dart run` (JIT).

## On a phone

```sh
flutter run --profile
```

Tap Run. The results are shown, can be copied as JSON, and are printed as
JSON to the log.

## On the command line

```sh
dart build cli -t bin/benchmark.dart -o build/cli
build/cli/bundle/bin/benchmark --json run1.json      # --quick for a fast check
```
