# Development

## Requirements

- Flutter 3.50 or later. The repository pins the version in `.fvmrc`; with
  [FVM](https://fvm.app) run `fvm install` once and prefix commands with
  `fvm` (`fvm flutter ...`, `fvm dart ...`).
- Xcode for iOS builds, Android Studio (or the Android SDK) and Java 17 for
  Android builds.
<!-- repo-specific: requirements -->
- Chrome for the web tests of `net_cache` (`dart test -p chrome`).
<!-- /repo-specific -->

<!-- repo-specific: layout -->
## Layout

A [pub workspace](https://dart.dev/tools/pub/workspaces) with one
`pubspec.lock` at the root:

| Directory | Package |
| --- | --- |
| `packages/net_cache` | HTTP cache for Dart (RFC 9111). Pure Dart, no Flutter. |
| `packages/net_http` | The native HTTP clients, with their own cache turned off. |
| `packages/net_image` | Network images for Flutter, cached with `net_cache`. |
| `packages/net_svg` | SVG images for `net_image`, drawn with `flutter_svg`. |

`net_image` depends on `net_cache`; `net_svg` depends on both and on
`flutter_svg`; `net_http` depends on none of them. Each package has an
`example` (Flutter apps for `net_http`, `net_image` and `net_svg`, a Dart
program for `net_cache`), a `README.md` and a `CHANGELOG.md`; `net_cache`,
`net_http` and `net_image` have a `lib/testing.dart` with test doubles.

Package rules:

- Dependencies come only from the Dart and Flutter teams. The one
  exception: `net_svg` gets `xml` and `petitparser` through `flutter_svg`.
  No package has native code of its own.
- No synchronous I/O on the main isolate, with one exception: the setters
  of `NetImage.defaultCache` and `NetImage.memoryCache` compare the
  directory of the new cache with those of the caches that they replace
  (`sameDiskDirectory` in `packages/net_image/lib/src/store_io.dart`), and,
  while a sign-out with a cache runs, with those of its caches that are
  closed (also for a default cache that `net_image` makes, and a cache of
  the app's own that it first loads an image through). A setter cannot wait,
  and a replaced cache on the same directory must be closed before the new
  one opens there. The compare creates the directory of the new cache and
  lets the system resolve the paths (`createSync`,
  `resolveSymbolicLinksSync`): about 10 µs a call on a local disk on Linux
  (5 to 25 µs), about 50 µs when it creates three levels, a few ms at worst
  under load, and longer on a network disk, where a call can stall.
- Timers stop when a cache is closed or a widget is disposed.
- The clock, the HTTP client and the store can be replaced, so every
  behavior can be tested without real time or network.
- Cache behavior tests are tables of cases (headers in, decision out).
<!-- /repo-specific -->

## Checks

Run these before opening a pull request; CI runs the same ones.

<!-- repo-specific: checks -->
```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
(cd packages/net_cache && dart test && dart test -p chrome && dart test -p chrome -c dart2wasm)
(cd packages/net_http && flutter test)
(cd packages/net_image && flutter test && flutter test --platform chrome test/web_cache_test.dart)
(cd packages/net_svg && flutter test && flutter test --platform chrome && flutter test --platform chrome --wasm)
dart run tool/check_readme_snippets.dart
```

`tool/check_readme_snippets.dart` compiles the Dart blocks of each package
README. A block that is not a complete example is preceded by
`<!-- no-check -->`.

### Stress test

`packages/net_cache/test/stress_test.dart` (tag `stress`, not on the web)
runs many operations at once on caches with disk and memory stores: reads
that pause, stop for a while with their file open, stop or are aborted,
stores, removals, clears, reopening the
store, against a fake server whose responses change and that answers in
random pieces, with errors and cut-off bodies, some with file operations
that fail or wait. It checks every body against its version (its ETag and
a header name the version, and the body is made from it), that no
operation hangs, that the store stays within its limits, that a close
with no operation running gives up none of its waits and takes less than
3 s, and, after the
store closes, one body and one headers file per entry and no temporary
file. The users of a run sign out one after the other: each
`clearAuthorized` and each `clear` is the sign-out of the user of that
moment, a response to an authorized request names its user, and no
request that starts once a sign-out has begun may get a response, or the
part of a body, of a user who was signing out or had signed out by then.
Each run
follows a seed: the operations and the server's answers
of a seed are the same at every run, while the timing of files and timers
varies, so a failure may need a few runs of its seed to show again.
`dart test` runs a few seeds; for more, or to run again the seed and the
number of operations that a failure prints:

```sh
cd packages/net_cache
dart test -t stress                                   # the default seeds
STRESS_SEED=1234 STRESS_OPS=600 dart test -t stress   # one seed
STRESS_SEEDS=200 STRESS_FIRST_SEED=1000 STRESS_OPS=600 dart test -t stress
```

The browser test (`test/stress_web_test.dart`) runs fixed seeds. The
weekly workflow runs many seeds on Linux, macOS and Windows.

### Sign-out rules

What a sign-out promises is written as tables of tests:
`packages/net_cache/test/sign_out_rules.dart` (each way in which the cache
would use a response of the user before, with each store),
`sign_out_file_failures_test.dart` (each kind of file operation that a
`clearAuthorized` and a `clear` of one `DiskStore` do and that its hooks
`debugBeforeFileOperation` and `debugBeforeIndexAppend` report, failing
or waiting; the store holds responses of the user, the part of an
interrupted download of that user and a response without credentials.
Other states and calls, such as a write in progress, a compaction of the
index or a close, do kinds that it has no rows for) and
`packages/net_image/test/sign_out_rules_test.dart` (the images). A row
that does not hold yet is skipped with the work that it waits for;
`--run-skipped` runs those too.

One of the promises: a sign-out that could not remove everything that it
removes tells it with an error whose `incompleteClear` is set (to the
`onError` of the cache, or of the store where the `net_cache` README says
so). Files that nothing names any more, from which no response can come
back, are not always told that way, and some not at all. For example,
when a `DiskStore` that could not open its directory sweeps what earlier
runs stored there, and cannot delete bodies or headers once the index
file and the files that describe partial bodies are gone, only the
`onError` of the store and the log are told of them, without
`incompleteClear`; the next store that opens the directory deletes them
while it opens (see "A sign-out while the store works in memory" in the
`net_cache` README).
<!-- /repo-specific -->

<!-- shared: versions -->
## Versions

### Rules

- **Flutter and Dart.** The lowest supported Flutter and Dart versions are
  raised only when a needed feature or fix requires it. `.fvmrc` pins the
  Flutter version used for development and CI, and may move to the latest
  stable release at any time.
- **Flutter beta.** A weekly workflow, which can also be run by hand,
  runs the analysis, the tests, the check of the README code examples and
  the example builds for Android and iOS (with Swift Package Manager and
  with CocoaPods) on the latest Flutter beta, to find breaking changes
  before they reach a stable release. Pull request CI runs on the pinned
  stable version only.
- **Build values follow Flutter.** The values below are the defaults of the
  lowest supported Flutter and of its plugin template. They are reviewed
  together whenever the lowest supported Flutter is raised. There are two
  exceptions: the podspec's `swift_version`, and the JDK of the CI jobs that
  run Robolectric on new Android versions.
- **Android.**
  - `compileSdk` and `minSdk` are Flutter's defaults. Packages do not set
    `targetSdk`; the app does.
  - The Android Gradle Plugin of the packages, the examples and CI, and the
    Kotlin Gradle plugin of the packages that use Kotlin, are the plugin
    template's values. Dependabot does not update them.
  - The examples use the latest Gradle and the latest versions of their
    other plugins.
  - Every `gradle-wrapper.properties` sets `distributionSha256Sum` to the
    checksum Gradle publishes for the distribution, so the wrapper rejects
    any other download. Update it together with `distributionUrl`.
  - Java code compiles for Java 17, and CI uses JDK 17. Only the CI jobs
    that run Robolectric on new Android versions use JDK 21.
  - Every API above `minSdk` sits behind a `Build.VERSION.SDK_INT` check.
    Each package's Android lint checks `NewApi` with `abortOnError = true`,
    and CI runs it.
- **iOS.**
  - The minimum iOS version and the Swift version are Flutter's defaults.
    The podspec's `swift_version` matches the `swift-tools-version` of
    `Package.swift` (not the plugin template's `5.0`).
  - Each package ships a privacy manifest (`PrivacyInfo.xcprivacy`) in its
    sources, declared as a resource in `Package.swift` and bundled by the
    podspec.
  - Packages support both Swift Package Manager and CocoaPods. CI builds
    both, with the current Xcode (`macos-latest`) and with the next Xcode
    (a runner chosen by name).
- **Dependabot.** Packages and examples have separate Gradle entries. The
  package entry ignores the Android Gradle Plugin and the Kotlin Gradle
  plugin; the example entry ignores the Android Gradle Plugin. Every entry
  waits 7 days after a release (`cooldown`), so that a malicious release is
  likely to be found and removed first; security updates do not wait. The
  GitHub Actions entry also updates the actions in `.github/actions/`.
- **GitHub Actions.** Every action is pinned to a full-length commit SHA,
  which the repository settings require. Flutter is installed by
  `.github/actions/setup-flutter`, the same file in every repository: it
  checks the release archive against the SHA-256 and the SDK against the
  commit in Flutter's release list.
- **pub dependencies.**
  - Dependencies use caret ranges (`^`). The lower bound is the oldest
    version that has the needed features and no known bug or vulnerability
    that affects the package. When a fix for such a problem is released, the
    next release raises the lower bound.
  - Each release reviews the changelogs and security advisories of the
    dependencies ([releasing.md](releasing.md)).
  - CI runs analyze and the tests with the versions in `pubspec.lock`,
    which Dependabot updates every week, and again after
    `flutter pub downgrade`.
  - Pull request CI runs `flutter pub get --enforce-lockfile`, which fails
    when `pubspec.lock` does not match the pubspecs or a downloaded package
    does not match its content hash. Commit `pubspec.lock` with every
    change to a pubspec.
- **Where versions are written.** The policy and the values live in this
  document. The README states only the requirements users need: the lowest
  supported Flutter (for example "Flutter 3.50 or later") and the minimum
  OS versions.

### Current values

| Item | Value |
| --- | --- |
| Flutter (lowest supported) | 3.50.0 |
| Dart (lowest supported) | 3.14.0 |
| Android compileSdk | 36 |
| Android minSdk | 24 |
| Android Gradle Plugin | 9.3.1 |
| Kotlin (packages that use Kotlin) | 2.4.20 |
| Java (compilation and CI) | 17 |
| JDK of CI jobs that run Robolectric on new Android | 21 |
| iOS minimum | 15.0 |
| Swift (Package.swift and podspec) | 5.9 |
<!-- /shared -->

<!-- repo-specific: version-exceptions -->
- No package has Android or iOS code of its own, so the Kotlin, Swift,
  podspec, privacy manifest and Android lint rules apply only through the
  dependencies (`cronet_http`, `cupertino_http`, `path_provider`).
- `net_cache` is a Dart package; it supports any Dart program with the Dart
  version of the lowest supported Flutter, so its README also names that
  Dart version.
- Without native code of their own, the packages have no Android lint, no
  next-Xcode job and no CocoaPods build in pull request CI: the examples
  are built for iOS with the default dependency manager on `macos-latest`,
  and the weekly workflow also builds them with CocoaPods.
<!-- /repo-specific -->

## Security

### Promises

What the packages protect, the places where that data is kept or passes
through, and the test, or the place in the code, that holds each promise.
A promise, in bold, is what every change is reviewed against. Its rows name
the places, failures, overlaps and restarts that are covered; the README of
the package tells the limits. Add a row with every change that adds a place
or a situation. This document is public:
report a weakness that is not fixed yet as `SECURITY.md` says, not here.

<!-- repo-specific: security-promises -->
Test files are in `packages/net_cache/test/` unless another package is
named. The `net_cache` README says which responses the cache marks as those
of an authorized request, when another tab learns of a sign-out, and what an
app does after an error with `incompleteClear`.

**Once `clearAuthorized` or `clear` has returned, and no error with
`incompleteClear` came, a new request, lookup, file, proxy URL or image of
that cache gets no response that was stored or requested before the call and
is marked as one of an authorized request.** The `net_cache` README names
the limits, such as a power loss right after the call, a write that another
tab ends during it, and a store of your own that does not pass `beforeClear`
on. The tables of tests that hold the promise are described in
[Sign-out rules](#sign-out-rules).

| Place and situation | Held by |
| --- | --- |
| Stored responses, revalidation, stale answers, lookups and prefetches, with each kind of store; the memory layer before a `DiskStore` and an `IndexedDbStore`; requests that start during the call | `sign_out_rules.dart`, run by `sign_out_rules_test.dart` (`MemoryStore`), `sign_out_rules_io_test.dart` (`DiskStore`) and `sign_out_rules_web_test.dart` (`IndexedDbStore`) |
| Kept parts of downloads, and `getFile`, with a `DiskStore` | `sign_out_rules_io_test.dart` |
| The next start, also when the app is killed right after the call, with a `DiskStore` and an `IndexedDbStore` | `sign_out_rules_io_test.dart`, `sign_out_rules_web_test.dart` |
| Downloads in progress: at each step from the request to the commit, nothing of them is stored | `sign_out_test.dart` |
| A file operation of the sign-out of a `DiskStore` that fails or waits | `sign_out_file_failures_test.dart`, `sign_out_part_left_test.dart` |
| A store that cannot remove a response, or whose clear fails | `sign_out_leftovers_test.dart`, `clear_failure_test.dart` |
| A `DiskStore` whose app is killed before the removal is written, once the mark of the sign-out is | `sign_out_marker_test.dart` |
| Files that `getFile` returned | `get_file_sign_out_test.dart` |
| Entries that `put` stored with `authorized`, or in place of a marked response | `put_authorized_test.dart` |
| Other caches and tabs with the same storage, once they learn of the call | `cleared_elsewhere_test.dart`, `indexed_db_tabs_test.dart` |
| URLs of the media proxy | `proxy_test.dart`, group `a sign-out` |
| Decoded images, images on screen and loads in progress, after `NetImage.clearAuthorized` or `NetImage.clearAll` | `packages/net_image/test/`: `sign_out_rules_test.dart`, `sign_out_test.dart`, `sign_out_cases_test.dart`, `sign_out_put_images_test.dart` |
| Images that the cache stored, after a sign-out of another tab, or after the app's own `clearAuthorized` or `clear` of the cache | `packages/net_image/test/cleared_outside_test.dart` |
| Widgets with fixed headers, also after a restart without a network | `packages/net_image/test/sign_out_fixed_headers_io_test.dart` |
| A default image cache that was replaced, and that the app did not close itself | `packages/net_image/test/replaced_default_cache_io_test.dart` |

**The value of a request's `Authorization` header is not stored or logged as
it is.**

| Place and situation | Held by |
| --- | --- |
| What a `DiskStore` and an `IndexedDbStore` hold, before and after a sign-out | `sign_out_rules.dart`, promise 4 |
| A response with `Vary: Authorization`: files, database records, log and errors; also what an earlier version stored, once the store has written it anew | `vary_hash_io_test.dart`, `vary_hash_web_test.dart` |
| Headers given to the media proxy: not in its URLs | `proxy_test.dart`: "sends the headers of urlFor, which are not in the URL" |

**With a cipher that authenticates, a body that was swapped with that of
another entry is not returned as that of the entry, and one that was changed
is a miss or ends with an error.**

| Place and situation | Held by |
| --- | --- |
| Files of a `DiskStore` | `disk_cipher_test.dart` |
| Bodies swapped in an `IndexedDbStore` | `indexed_db_store_test.dart` |

**The media proxy listens on 127.0.0.1, and answers only requests that have
its token, for origins that were registered with `urlFor` or found in an HLS
playlist.**

| Place and situation | Held by |
| --- | --- |
| Address, token, origins that were not registered, other methods, URLs that are not http(s) or have credentials | `proxy_test.dart`, group `security` |
| Tokens and origins of before a sign-out | `proxy_test.dart`, group `a sign-out` |

**A `DiskStore` does not open a directory without an index whose folders
hold files of others, and does not delete those files, also at a sign-out.**
`foreign_folders_io_test.dart` holds it.
<!-- /repo-specific -->

### Review

- Every pull request gets a security review by a reviewer who did not write
  the change. A change that touches a promise gets two.
- The review ends with the commit status `security-review` on the reviewed
  commit, which the `main` branch requires. It does not carry over to a new
  commit: review that one again.
- Any open finding, or anything that could not be checked, keeps the pull
  request from being merged. Documenting a weakness, leaving it for the next
  version or skipping its test does not close it.
- A fix comes with a test that fails without it.
- One pull request has one purpose and stays small enough to be read in
  full: split it when it changes more than about 1,000 lines besides tests
  and generated files.

## Pull requests and CI

- Work on a branch, open a pull request and squash-merge it once every CI
  job and the [security review](#review) pass. The squash commit takes the
  pull request's title and the messages of its commits, so write each
  commit message as it should read on main.
- Workflows run with read-only repository permissions (`contents: read`)
  and use no secrets. Pull requests from forks use the `pull_request`
  event, never `pull_request_target`. Workflows of first-time contributors
  wait for approval.
- Actions are pinned to a full commit SHA, with the version in a comment.
  Dependabot updates them.
- Pull requests that change only Markdown files and `docs/` skip the builds
  and tests that the change cannot affect; required checks still report.

<!-- repo-specific: ci -->
CI (`.github/workflows/ci.yaml`) runs these jobs on the stable Flutter in
`.fvmrc`, for pull requests and pushes to `main`. A push to a release branch
(`release/**`) runs them through `.github/workflows/ci-release.yaml`, named
`release / <job>`, until the branch has an open pull request; from then on
only the pull request's run checks each push.

- `analyze-test`: format, analyze, the README code examples, the tests of
  every package, example and benchmark, and `dart pub publish --dry-run` of
  every package. It always runs.
- `analyze-test-lowest`: analyze and the tests after `flutter pub
  downgrade`. The root `pubspec.yaml` raises two lower bounds of tools
  (`frontend_server_client`, `platform`) whose oldest versions do not run
  on the current Dart SDK.
- `net-cache-platforms`: the `net_cache` tests on macOS and Windows, and in
  Chrome with JavaScript and WebAssembly.
- `net-svg-web`: the `net_svg` widget tests in Chrome with JavaScript and
  WebAssembly. Tests that decode raster images are skipped there, since
  decoding does not finish in browser widget tests.
- `build-android`, `build-web` and `build-apple` (iOS simulator and macOS):
  the `net_http` and `net_image` examples.
- `build-desktop` (Linux and Windows): the `net_http` example, with the
  platform folders that `flutter create` adds during the job.

`analyze-test` always runs. The other jobs wait for the `changes` job
(`.github/workflows/changes.yaml`), which tells whether a pull request
changes more than `*.md` files and `docs/`. When it does not,
`analyze-test-lowest` is skipped and the matrix jobs run on Linux with every
step skipped, so that their checks still report.

The benchmark workflow (`.github/workflows/benchmark.yaml`) runs the
`net_cache` benchmarks (`packages/net_cache/benchmark`, see its README: the
disk store, first fetches and the first byte of the proxy) on pull requests
and pushes to `main` that change `packages/net_cache`, `packages/net_image` or
the workflow, and weekly on `main`. It runs the compiled benchmark three
times, takes the median of each result, and compares them with the latest run
on `main` (kept in the Actions cache). It adds a warning for each result 30%
or more slower (and, for times, at least 0.5 ms or 0.05 µs slower), and for
each result over its limit (a 99th percentile of the slices of the cache's
work over 2 ms, index memory over 500 bytes per entry); the longest slices and
event-loop pauses, which include garbage collection, and the slices of
`entries()` are shown for reference only. It never fails for these, since
shared runners vary. The table is in the run summary and the results are an
artifact of the run. A run on `main` becomes the next reference.

The disk store benchmarks run on a phone in the Flutter app in
`packages/net_cache/benchmark` (`flutter run --profile`), where the slice
limit is 8 ms. The numbers in the `net_cache` README come from profile
builds (AOT) on a mid-range Android phone and an iPhone, never from
`dart run`. The times of the body digest, in its paragraph of that README,
are an exception: they were measured on a Mac, compiled ahead of time, and
in Chrome, as the paragraph says.

`packages/net_image/benchmark` measures the BlurHash decoding and encoding
the same way, from the command line (`dart build cli`, since a dependency
has build hooks) or in its Flutter app; decoding to 32 × 32 has a limit of
1 ms; these do not run in CI. It also measures the time to show 12
images from the disk cache after a restart, with its Linux desktop app in
profile mode (each run a new process): the benchmark workflow runs that
one on changes to `net_image` or `net_cache` too, and compares it with the
latest run on `main` in the same way.

The weekly workflow (`.github/workflows/weekly.yaml`) runs the analysis, the
tests, the README code examples, the web tests and builds, and the Android and
iOS builds (with Swift Package Manager, and with CocoaPods for the example
that has iOS plugins) on the latest Flutter beta. On the Flutter version of
`.fvmrc`, it also runs the stress test of `net_cache` with many seeds, the
tests of `net_cache` and `net_image` on Linux with as many busy processes as
CPUs, and the tests of `net_cache` on Windows five times. To run it on a
release branch, start it by hand (a schedule runs on the default branch only):

```sh
gh workflow run weekly.yaml --ref release/<version>
```
<!-- /repo-specific -->

## History and commits

- Everything pushed is public and stays in the history, even after it is
  removed from a later commit. Check the diff and the commit message before
  every push.
- Never commit secrets (tokens, keys, passwords) or personal details (email
  addresses, local paths, user or machine names), including in scripts,
  sample output and logs.
- Commits use the GitHub `noreply` email address.
- `main` is changed only through pull requests; its history is never
  rewritten.

Releases follow [releasing.md](releasing.md).
