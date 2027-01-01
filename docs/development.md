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

`net_image` depends on `net_cache`; `net_svg` depends on both, on
`flutter_svg` and the packages that it parses with; `net_http` depends on
none of them. Each package has an `example` (Flutter apps for `net_http`,
`net_image` and `net_svg`, a Dart program for `net_cache`), a `README.md`
and a `CHANGELOG.md`; `net_cache`, `net_http` and `net_image` have a
`lib/testing.dart` with test doubles.

Package rules:

- Dependencies come only from the Dart and Flutter teams. The one
  exception: `net_svg` uses `xml` (and `petitparser` through it), which
  `flutter_svg` depends on too. No package has native code of its own.
- `svg_limits.dart`, `svg_work.dart` and `svg_dashes.dart` in
  `packages/net_svg/lib/src` read elements, attributes, references and
  dashes the way `vector_graphics_compiler` does, and `svg_output.dart`
  counts what `vector_graphics` draws (see
  [What an SVG costs](#what-an-svg-costs)). Of elements with the same id, each
  reference counts all of them. When a new version of these packages
  comes out, compare them (`parser.dart`, `parsers.dart`, `node.dart`,
  `resolver.dart`, `visitor.dart`, `numbers.dart`, `colors.dart` and
  `constants.dart` in `lib/src/svg`, and `lib/src/geometry/path.dart`, of the
  first; `lib/src/listener.dart` of the second), and update the versions in
  the comments. Lengths of dashes are written into the SVG as they were
  counted: when a check has to calculate with another value, write that one
  too, so that the parser cannot read it in another way.
- `net_svg` lets `net_image` keep fewer parsed SVG images when all of them
  need much: `SvgFormat.maxCachedImages` is 1 while `net_image` takes a new
  one, which is when it asks (`svg_parsing.dart`). `svg_needs_test.dart` fails
  when it asks at another time.
- `packages/net_svg/lib/src/worker/svg_worker.js` is compiled from
  `svg_worker.dart` next to it. After a change to that file or to the code
  that it imports, to `pubspec.lock` or to `.fvmrc`, compile it again with
  `dart run tool/build_svg_worker.dart`, in the same pull request. The
  result is the same on every computer; CI compiles it too and compares. The
  worker tells the page its version: with each new version of `net_svg`, change
  `worker_version.dart` too (`worker_version_test.dart` compares it), and
  compile the worker again.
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
(cd packages/net_image && flutter test && flutter test --platform chrome test/web_cache_test.dart test/readme_sign_out_web_test.dart test/readme_user_images_test.dart)
(cd packages/net_svg && flutter test && flutter test --platform chrome && flutter test --platform chrome --wasm)
dart run tool/check_readme_snippets.dart
dart run tool/build_svg_worker.dart --check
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

### Interrupted downloads

The cache continues no interrupted download and keeps no part of one,
whatever the store and the `ResumeOptions`: before it would keep, read or
continue one, it asks `continuesDownloads` in
`packages/net_cache/lib/src/resuming.dart`, which is false in every app. The
code that does it stays, with its tests, which turn it on while
they run, by `debugContinuesDownloads` there
(`packages/net_cache/test/continue_downloads.dart`). No library exports that
switch, and it does nothing without assertions (`switches_io_test.dart`).
The tests of a sign-out run without it, and those about a kept part with it
too.

### Random SVG files

`packages/net_svg/test/svg_random_test.dart` parses SVG files that
`random_svg.dart` makes: each must be refused or parsed in a short time,
with little memory, a small result, and no more dashes than were counted.
`svg_frame_test.dart` draws those that `random_drawing.dart` makes, each as
often as the limits allow, or rather a part of that, and finds what takes much
longer, or much more memory, than was counted. The files of a seed are always
the same, and `flutter test` runs a few. Run many others before a release, and
after a change to the limits, to `vector_graphics_compiler` or to Flutter:

```sh
cd packages/net_svg
flutter test test/svg_random_test.dart --dart-define=svgs=20000 --dart-define=seed=2
flutter test test/svg_frame_test.dart --dart-define=drawings=300 --dart-define=seed=2
flutter test test/svg_frame_test.dart --dart-define=drawings=300 --dart-define=seed=2 --enable-impeller
```

Handle a file that fails as a weakness of the published versions until it is
shown that they do not have it (see
[releasing.md](releasing.md#fixing-a-vulnerability)).

### What an SVG costs

`countOutput` (`packages/net_svg/lib/src/svg_output.dart`) reads the parsed
SVG with `vector_graphics_codec`, as `vector_graphics` does when it draws,
and adds up what a frame takes. This is every command of the codec 1.2.0:

| Command | What counts | What makes no difference |
| --- | --- | --- |
| `onSize` | All sizes are compared with a square as wide as the shorter side of the SVG, which counts as about 1,000 × 1,000 pixels: a part of the SVG can fill the screen, for example with `BoxFit.cover`. A side that is infinite, zero or negative is 300 or 150, as it is shown and cut off (`SvgSize`) | |
| `onPathStart`, `onPathMoveTo`, `onPathLineTo`, `onPathCubicTo`, `onPathClose` | The lines, the parts into which a renderer divides a curve, their length, the ways between them, how far they turn, and the box around them | The fill type |
| `onPathFinished` | | It has no number |
| `onPaintObject` | The width of a line, how far its corners go, round ends and corners, the gradient, and the blend mode: for a layer, one that clears what is around it counts as `onMask` | The color, and other ends |
| `onPaintBlur` | Three images as large as what is drawn, two for a layer, also outside of the SVG and of the open clips, and the work to fill them and what is around | |
| `onLinearGradient`, `onRadialGradient` | The number of colors | The colors and where they are: a pixel goes through all of them |
| `onDrawPath` | Each time: the lines of the path, more for the curves of a wide line, and for the parts of a stroke that go through all of the SVG; how often its triangles, with the pixels at their sides, and the box around it fill the SVG, a line as one pixel wide at least and each triangle as some pixels; the colors, once and for each of these pixels; the blur of the paint, and for its blend mode a copy of what is below, with an image of all that has a pattern, 2.25 times as large | |
| `onSaveLayer`, `onRestoreLayer` | A layer as large as what is in it, in the open clips, on the screen of a phone that is 2.25 times as long as wide, and around it as far as the open layers are blurred; how many are in each other; the change to another image | |
| `onMask` | Two layers as large as the open clips, whatever is in them | |
| `onClipPath` | Its lines and what it fills, now and again for each layer in it | |
| `onPatternStart` | The pixels of its image, with those of the other patterns and the embedded images, and how many times longer than wide it is. One that is less than half a pixel wide or high is refused. What is drawn in it, and its layers, count as many times as its image is larger than 1,000 × 1,000 pixels | Where it is |
| `onTextConfig`, `onDrawText` | Each time, for the fill and for the line: the characters, each as one that is drawn on its own, and their kind, the number of the font names for each character and their length, the dots or waves under them, the size of the letters, their images or their curves, and the colors for each pixel. A blur or a blend mode counts for each part that can have another font or direction than the one before, as far as the characters show it | The weight, the color of the decoration and the anchor |
| `onTextPosition`, `onUpdateTextPosition` | How much larger the letters are, and that the text before is drawn only now, in the layers and clips that are open here | Where they are |
| `onImage` | The pixels of the image, the largest size that its file states (`image_header.dart`, `svg_images.dart`) | The format that the SVG states |
| `onDrawImage` | Each time: it fills the SVG once, also in a pattern | Where it is |
| `onDrawVertices` | Refused: the compiler makes none | |

Layers are also counted one by one, however small they are: one for each
layer, two for a mask, one for what is drawn with a blend mode (two with a
pattern), and three for what is drawn with a blur (two more for a layer), in a
text for each of its parts. An SVG can use all of one of the two limits and a
quarter of the other.

A number that is counted and is infinite, not a number or past 1,000,000,000
is refused before it is counted, and so is an SVG with a command that is not
in the table. Only the positions of a gradient can be any number, since good
SVG files have such ones: `gradient_positions_test.dart` draws them. When a
new version of the codec has another command,
`svg_output_test.dart` does not compile any more, here and in the weekly
workflow, which takes the newest versions: count it, and add it to the table
and the test.

`SvgLayout` (`svg_layout.dart`) follows the codec. It refuses a parsed SVG whose
commands are not in the order in which the compiler writes them, whose numbers
are not 0, 1, 2 and so on, that uses what is not there, or that has more or
fewer bytes. `format_test.dart` reads the source of the codec and of the
compiler. When it fails, a new version writes something else: correct
`svg_layout.dart` and the tables here, then the test.

Until then, all SVG files can be refused in an app that has this version. So the
error says whether the reason is the SVG: one with all kinds of parts
(`svg_sample.dart`) is read too, and when that fails, `net_svg` does not know the
format of the packages. The page has no compiler, so the file has what the
worker makes of it. `web/svg_worker_test.dart` compares the two: when it fails
after a change to the worker, put the bytes that it prints there.

The codec has 16 bits for some of what it writes. Each has a limit here:

| 16 bits for | The most | What refuses more |
| --- | --- | --- |
| The number of a path, of a gradient, of a text, of a text position, of an image and of a pattern, and one for fills and lines together | 65,535 of each kind, from 0: the number 65,535 means that there is none | `SvgLayout` in `svg_layout.dart`, after the parsing, before anything is drawn |
| The length of a text | 65,535 bytes in UTF-8, one of them for the space that the parser can put before it | `svg_limits.dart`, before the parsing |
| The length of a `font-family` | 65,535 bytes in UTF-8 | `svg_limits.dart`, before the parsing |
| The number of the colors of a gradient, and of their positions | 65,535 elements in it | `svg_limits.dart`, before the parsing |
| The numbers of the points of triangles | The compiler makes none | `onDrawVertices` |

The other lengths, those of a path and of the data of an image, have 32 bits,
and the other limits are far below that. What has 8 bits is one of a few
values of the compiler, such as a blend mode. A path has 16 bits for a
coordinate only with an option of the compiler that `net_svg` does not set.
`svg_order_test.dart` reads what was written, and compares all values with those
of the parsed SVG, also of the longest texts and gradients that a limit allows.

### Sign-out rules

What a sign-out promises is written as tables of tests:
`packages/net_cache/test/sign_out_rules.dart` (each way in which the cache
would use a response of the user before, with each store),
`sign_out_file_failures_test.dart` (each kind of file operation that a
`clearAuthorized` and a `clear` of one `DiskStore` do and that its hooks
`debugBeforeFileOperation` and `debugBeforeIndexAppend` report, failing
or waiting; the store holds responses of the user and a response without
credentials, and in a second run of the table the part of an interrupted
download of that user too. Other states and calls, such as a write in
progress, a compaction of the index or a close, do kinds that it has no rows
for) and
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
| Parts of interrupted downloads: none is kept or continued, and those that an earlier version left go | `interrupted_downloads_test.dart`, `interrupted_downloads_io_test.dart` (`DiskStore`) and `interrupted_downloads_web_test.dart` (`IndexedDbStore`) |
| `getFile`, with a `DiskStore` | `sign_out_rules_io_test.dart` |
| The next start, also when the app is killed right after the call, with a `DiskStore` and an `IndexedDbStore` | `sign_out_rules_io_test.dart`, `sign_out_rules_web_test.dart` |
| Downloads in progress: at each step from the request to the commit, nothing of them is stored | `sign_out_test.dart` |
| An answer that arrives after the call, or right before the store would get it: a response, a refresh in the background, a 304, a response to `HEAD`, a 404 or a 410, however the cache knows that the request is authorized. The file lists where such an answer can go | `sign_out_late_answer_test.dart` |
| A request that is found to be authorized only later: by the headers of a builder, or by those with which the HTTP client sent it, as its response tells; and a test of the app that throws | `authorized_later_test.dart` |
| Requests that share a download: none made after the call shares one with a request made before it, whatever it waits for. The file lists each kind of request | `sign_out_shared_fetch_test.dart`, `sign_out_shared_fetch_io_test.dart`, and `packages/net_image/test/sign_out_shared_load_test.dart` for images |
| A request made before the call that waits for the server to confirm a stored response, for the store, for the app to give its headers or its URL, for a connection or for a retry, whether the cache knows it as an authorized one or not: it returns nothing of the store after the call, and is not sent any more, and neither is one for the rest of a body that was not read for a while. One made after the call goes on, also when several caches or tabs sign out together. A later step of a sign-out in steps (see `clearAuthorizedKeys`), also one that another tab tells, is a call of its own for an authorized one, and leaves the others alone. One place of the package sends requests, and asks first | `request_before_sign_out_test.dart`, `sign_out_steps_test.dart`, `waits_at_sign_out_test.dart`, `sign_out_paused_body_test.dart`, `one_place_that_sends_io_test.dart`, `request_before_sign_out_web_test.dart` (`IndexedDbStore`), and `packages/net_image/test/request_before_sign_out_test.dart` for images |
| A file operation of the sign-out of a `DiskStore` that fails or waits | `sign_out_file_failures_test.dart`, `sign_out_part_left_test.dart` |
| A store that cannot remove a response, or whose clear fails | `sign_out_leftovers_test.dart`, `clear_failure_test.dart` |
| Removals of the same response that overlap | `stored_during_removal_test.dart`, `stored_during_removal_io_test.dart` |
| A `DiskStore` whose app is killed before the removal is written, once the mark of the sign-out is | `sign_out_marker_test.dart` |
| Files that `getFile` returned, and a `getFile` that would make its request again, or made it again before the call | `get_file_sign_out_test.dart`, `get_file_again_test.dart` |
| An app with a cache for each user, with a `DiskStore`, also one that shows images: ids that are no names of a directory, calls that overlap, a close that fails, a directory that cannot be used at first, what other users and an earlier version of the app left, a server that does not confirm the end of a session or does not say who is signed in, a sign-in that fails or whose answer comes late, what the app has noted of its user when it ends, a start without a network, and images that are shown, load, wait, or are confirmed or fetched ahead while another user comes | `readme_per_user_test.dart`, and `packages/net_image/test/readme_sign_out_io_test.dart` for images |
| A cache that keeps nothing of a user, for the cookies of a browser: users who change at any moment, also while requests are in progress, what an earlier version of the app stored, and a database for each user in tabs of different users | `readme_page_per_user_test.dart`, `readme_page_per_user_web_test.dart` (`IndexedDbStore`), and `packages/net_image/test/readme_sign_out_web_test.dart` for images |
| An app whose credentials are in another header: an `isAuthorized` that counts it, for both caches of `NetImage` too, and what an earlier version stored without it | `readme_another_header_io_test.dart`, `readme_another_header_web_test.dart`, and `packages/net_image/test/readme_another_header_io_test.dart` for images |
| The images of a user when the HTTP client adds the credentials, in an app that goes on when the user changes: bytes from that client, shown with `Image.memory` | `packages/net_image/test/readme_user_images_test.dart` |
| The steps of a sign-out for a client that adds the credentials, with a cache for each user and each kind of store: the requests that wait, those that write at the server too, the files that `getFile` returned, several caches, two sign-outs at the same time, another tab that closes its cache and loads the page again, a late response, and another user without a sign-out before | `readme_sign_out.dart`, run by `readme_sign_out_test.dart`, `readme_sign_out_io_test.dart` and `readme_sign_out_web_test.dart` |
| An app that ends, or a page that loads again, at any moment of a sign-out; and an app whose call at the start fails, which lets no user sign in until it works | `readme_sign_out_io_test.dart`, `readme_sign_out_web_test.dart`, and `packages/net_image/test/readme_sign_out_io_test.dart` for images |
| Users whom only a `cacheKey` tells apart, in the forms that the README names | `cache_key_per_user_test.dart` |
| A shared cache whose HTTP client adds the credentials, with an `isAuthorized` that tells so: the requests that wait end | `shared_client_credentials_test.dart` |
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

**An SVG from any source is parsed away from the main isolate, or from the
page (not in debug builds, except on the web), and its parser is ended when
its time is over. One that is past a limit of the `net_svg` README is not
drawn, and others wait for it no longer than its time, once the parser
runs, or than twice its time when the memory grew too much, and 30 seconds
more for its embedded images. Of those that wait, one place takes the smallest
file, and the other one the file that has waited longest. On the web, files of
more than 64 KB get only the second one, in turn with the smallest of them. One
that waits is not decompressed, and a worker that parsed a large file is
replaced before the next one. The limits of the memory, and of the work for a
frame that does not depend on the size, are for all parsed SVG images
together. The limits of the layers and of the rest of the work are for each
SVG, however often it is shown. Those of the layers and of the work do not
apply to an image that the app shows with `SvgOptions(trusted: true)`.** The
checks before the parsing limit the memory for what they count. As a second
limit, except on the web, the parser is ended when the memory of the app has
grown too much, and runs once more on its own. Test files are in
`packages/net_svg/test/`.

| Place and situation | Held by |
| --- | --- |
| The size of the body, and of a compressed one, which is not decompressed past the size that it states | `net_svg_test.dart`, group `svgz` and "bodies larger than maxBytes fail to decode"; `svgz_test.dart` |
| The declarations of a DOCTYPE | `doctype_test.dart` |
| Before the parsing: elements and attributes, also those that are not drawn, values and references, filters and dashes | `svg_limits_test.dart`, `svg_dashes_test.dart` |
| Random elements, attributes, values and references | `svg_random_test.dart` |
| The time, the memory, SVG images that wait for others (their order, and that they are not decompressed) or that failed before, and errors between them | `svg_queue_test.dart` |
| A web worker that does not start: nothing is parsed on the page; one that dies or whose time is over, the one of a large file, one of another version of the package (the page asks the server for the script once more), and the numbers for the time | `web/svg_worker_test.dart` |
| Parsed away from the main isolate in profile and release builds, and what the parser prints is not in their log, except on the web | Not a test: tests run in debug mode. `parseSvgAway` in `svg_queue.dart`, `_compile` in `svg_job_io.dart` |
| A page with Trusted Types | `web/svg_trusted_types_test.dart` |
| After the parsing: the size, patterns, layers, the work for a frame, gradients without colors, very wide lines, and more shapes, colors or texts than the format of the renderer can count | `svg_output_test.dart`, `gradient_positions_test.dart`; from a file, in the worker, `web/svg_worker_test.dart` |
| After the parsing: that all is in the form that the compiler writes, and whether the error says that the SVG is the reason | `svg_layout_test.dart`, `svg_order_test.dart`; for new versions of the packages, `format_test.dart` |
| Random drawings, really drawn | `svg_frame_test.dart` |
| All parsed SVG images together, shown or kept, in any order, their raster images in the image cache, and those that failed for the others, once there is room | `svg_needs_test.dart` |
| How many of them `net_image` keeps | `svg_parsing_test.dart` |
| Embedded images, before they are decoded | `svg_images_test.dart` |
| A raster image with more pixels than a screen has | `net_svg_test.dart`, "toImage refuses a size that no screen has" |

**An SVG makes no requests of its own.** `svg_requests_test.dart` holds it, and
"external references are not loaded" in `net_svg_test.dart`.

**An SVG is cut off at the size in which it is shown, unless `clipToViewBox`
is false, whatever size it states.** The edge is smoothed, so the pixel next to
it can get some of the color. `net_svg_test.dart` holds it: the group "the size
in which an SVG is shown".

**What an image with `SvgOptions(trusted: true)` may do does not apply to the
same SVG without it**, in whatever order they are loaded. While the one without
it loads, `net_image` can show the drawing of the trusted one for it.
`svg_trusted_test.dart` holds it, also that the other limits stay.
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

- `analyze-test`: format, analyze, the README code examples, the compiled
  web worker of `net_svg`, the tests of every package, example and
  benchmark, and `dart pub publish --dry-run` of every package. It always
  runs.
- `analyze-test-lowest`: analyze and the tests after `flutter pub
  downgrade`. The root `pubspec.yaml` raises two lower bounds of tools
  (`frontend_server_client`, `platform`) whose oldest versions do not run
  on the current Dart SDK.
- `net-cache-platforms`: the `net_cache` tests on macOS and Windows, and in
  Chrome with JavaScript and WebAssembly.
- `net-svg-web`: the `net_svg` tests in Chrome with JavaScript and
  WebAssembly, and a web build of its example. Tests that decode raster
  images are skipped there, since decoding does not finish in browser widget
  tests.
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
CPUs, the tests of `net_cache` on Windows five times, and the tests of
`net_svg` with the newest versions of its dependencies, that one on the beta
too. GitHub tells only the user who last changed the time of the schedule that
a run failed, as that user has set for "Actions" in the notification settings.
To run it on a release branch, start it by hand (a schedule runs on the default
branch only):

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
