# net_image

Network images for Flutter: `NetImage(url)` caches on disk and in memory,
decodes at the displayed size, shows images that are already loaded
without flicker, handles errors without exceptions, and cancels downloads
that are no longer needed. Caching follows the HTTP standard through
[`net_cache`](https://pub.dev/packages/net_cache).

```dart
const image = NetImage('https://example.com/photo.jpg');
```

**Requirements:** Flutter 3.50 or later. Android 7.0 (API 24), iOS 15 and
macOS 12 or later, Windows, Linux and the web (JavaScript and
WebAssembly). No native code. A macOS app needs the
`com.apple.security.network.client` entitlement in
`macos/Runner/DebugProfile.entitlements` and `Release.entitlements` to
reach the network. A Flutter app for Android needs
`<uses-permission android:name="android.permission.INTERNET"/>` in
`android/app/src/main/AndroidManifest.xml` for release builds (Flutter's
template has it only in the debug and profile manifests).

> **Status:** 0.2.x. Breaking changes come with a new minor version
> (0.3.0).

## Contents

- [Getting started](#getting-started)
- [Common settings](#common-settings)
- [Showing images without flicker](#showing-images-without-flicker)
- [BlurHash placeholders](#blurhash-placeholders)
- [Memory: decoding at the displayed size](#memory-decoding-at-the-displayed-size)
- [Caching](#caching)
- [Signing out](#signing-out)
  - [When a sign-out cannot remove everything](#when-a-sign-out-cannot-remove-everything)
  - [Signing out on the web](#signing-out-on-the-web)
- [When an image changes on the server](#when-an-image-changes-on-the-server)
- [Errors and retries](#errors-and-retries)
- [Network use](#network-use)
- [Prefetching and uploads](#prefetching-and-uploads)
- [Signed URLs and cloud storage](#signed-urls-and-cloud-storage)
- [App-wide settings](#app-wide-settings)
- [SVG and other formats](#svg-and-other-formats)
- [On the web](#on-the-web)
- [Notes](#notes)
- [Testing](#testing)
- [Maintenance](#maintenance)
- [License](#license)

## Getting started

```sh
flutter pub add net_image
```

```dart
import 'package:net_image/net_image.dart';

const avatar = NetImage('https://example.com/avatar.png', width: 48, height: 48);
```

Images loaded with an `Authorization` or `Cookie` header are cached too.
**When the user signs out or switches accounts, clear the credentials and
call `NetImage.clearAuthorized()`**, so that the next user is not shown
the previous user's images: see [Signing out](#signing-out), also for
the limits.

## Common settings

```dart
final image = NetImage(
  'https://example.com/photo.jpg',
  width: 120,
  height: 120,
  fit: BoxFit.cover,
  placeholder: const ColoredBox(color: Color(0x11000000)),
  errorBuilder: (context, error, retry) =>
      TextButton(onPressed: retry, child: const Text('Reload')),
  headers: {'x-api-key': 'key-of-the-app'},
  onLoad: (info) => debugPrint('from ${info.source}'),
);
```

- `headers` are fixed for the widget. Pass credentials (what the cache
  counts: by default an `Authorization` or `Cookie` header, also one with a
  key that all users share; the `x-api-key` above is not counted) with a
  `headersBuilder`: a widget with them in fixed `headers` shows its
  `errorBuilder` after a sign-out (see [Signing out](#signing-out)).
- A null, empty or invalid URL shows the error widget; nothing is thrown.
- `errorBuilder` gets a `NetImageLoadException`:
  `NetImageHttpStatusException` (with `statusCode`),
  `NetImageNetworkException`, `NetImageTimeoutException`,
  `NetImageDecodeException`, `NetImageInvalidUrlException` or
  `NetImageCancelledException`. Expected failures are never thrown or sent
  to `FlutterError.onError`, so crash reporting stays clean. `onError` and
  the `onError` of `NetImage.configure` receive them too (not the
  `NetImageCancelledException` of a widget that does not load for its fixed
  `headers` of before a sign-out or a clear of its cache: see
  [Signing out](#signing-out)).
- `loadingBuilder` shows download progress.
- `onLoad` tells where the image came from (`NetImageLoadInfo.source`):
  `memory` (already decoded), `cache`, `revalidated`, `network` or
  `stale` (shown while it is revalidated, or because the server or the
  network failed). `cacheInfo` has the cache metadata, and `format` the
  added format that showed it (such as `svg`), if any.
- The other arguments of Flutter's `Image` (`alignment`, `repeat`,
  `centerSlice`, `color`, `colorBlendMode`, `opacity`, `filterQuality`,
  `isAntiAlias`, `semanticLabel`, `excludeFromSemantics` and so on) work
  the same, with the same defaults. Placeholders and error widgets get the
  same `width` and `height`, so the layout does not move.
- Without a `fit`, a raster image uses `BoxFit.scaleDown` (`BoxFit.fill`
  with a `centerSlice`), as `Image` does, so it is never drawn larger than
  its size. An added format that is sharp at any size, such as SVG, uses
  `BoxFit.contain`, so it fills its box. A given `fit` applies to every
  format. With `NetImage.provider`, the widget that paints the image (such
  as `DecorationImage`) chooses the fit.

`NetImage.provider(url)` returns an `ImageProvider` for
`DecorationImage`, `CircleAvatar.backgroundImage`, `Ink.image` and
`precacheImage`.

## Showing images without flicker

- An image already decoded (in Flutter's `ImageCache`) appears in the first
  frame, with no placeholder and no fade: when going back to a page, when
  scrolling back, and when a parent rebuilds.
- An image read from the disk cache appears without a placeholder unless
  it takes longer than 150 ms (`placeholderDelay`).
- Only images downloaded from the network fade in (250 ms; `fadeIn`,
  `fadeInDuration`, `fadeInCurve`), over the placeholder if it was shown.
- The image key compares by value (URL or `cacheKey`, scale, decoded size
  and fit, animation, device pixel ratio, format options and the
  `NetCache` given to the image), never headers, so rebuilds do not
  reload.
- `Hero` works from the first flight: while a new size decodes, another
  decoded size of the same image is shown.
- `keepOldImageOnUrlChange: true` keeps the previous image until the new
  URL's image is ready (only one previous image is kept).
- `thumbnailUrl` shows a small image first and cross-fades to the full
  image. If the full image fails, the thumbnail stays and only `onError` is
  called (`showErrorOverThumbnail: true` shows the error widget instead).
- `animate: false` stops GIF and WebP animations on their first frame.

## BlurHash placeholders

A BlurHash is a short string (28 characters with 4 × 3 components, up to
166 with 9 × 9) that describes a blurred version of an image. Sent with
the image's URL, for example in the same API response, it shows the
image's colors while the image loads:

```dart
const photo = NetImage(
  'https://example.com/photo.jpg',
  width: 300,
  height: 200,
  fit: BoxFit.cover,
  blurHash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj',
);
```

- The string is decoded in plain Dart in the first frame (up to 0.21 ms
  for 4 × 3 components on the phones of the table below), to 32 pixels on
  the longer side with the aspect ratio of `width` and `height` (square
  when they are not both given), and stretched over the space of the image
  with its `fit` (`BoxFit.fill` when there is none) and `alignment`, with
  smooth color between the pixels. The 200 most recently decoded BlurHash
  images are kept in memory.
- It is a placeholder: it appears after `placeholderDelay` like any other,
  and it wins over `placeholder` and `placeholderBuilder` (a debug warning
  says so when both are set).
- An invalid string is not shown, and the placeholder (if any) is shown
  instead, with a debug warning; nothing is thrown.
- `blurHashPunch` raises (above 1.0) or lowers the contrast.

The algorithm is the published BlurHash algorithm, so strings made by any
BlurHash encoder work. Make one where the image is uploaded, once, and
store it next to the image's URL. In the app,
`BlurHash.encode` makes one from a `ui.Image`; it scales the image down to
64 pixels a side and computes the string in another isolate (in the same
isolate on the web):

```dart
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:net_image/net_image.dart';

Future<String> blurHashOf(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
  final frame = await codec.getNextFrame();
  codec.dispose();
  try {
    // 4 × 3 components; up to 9 × 9 keeps more detail in a longer string.
    return await BlurHash.encode(frame.image);
  } finally {
    frame.image.dispose();
  }
}
```

`BlurHash.decode` returns the pixels of a string, for drawing it
elsewhere. The times are measured by the benchmarks in
[`benchmark/`](https://github.com/metal-president/flutter_net/tree/main/packages/net_image/benchmark),
with version 0.2.1, as profile builds on a Galaxy A53 5G (Android 14) and
an iPhone SE (3rd generation) (iOS 18.7.1), medians of 3 runs. Decoding a
string to 32 × 32 pixels has a limit of 1 ms, since it runs in the first
frame.

| BlurHash | Galaxy A53 5G | iPhone SE (3rd generation) |
| --- | ---: | ---: |
| Decode 4 × 3 components to 32 × 32 pixels | 0.15 ms | 0.21 ms |
| Decode 4 × 3 components to 32 × 18 pixels | 0.09 ms | 0.08 ms |
| Decode 9 × 9 components to 32 × 32 pixels | 0.38 ms | 0.29 ms |
| Encode 64 × 64 pixels, 4 × 3 components | 1.1 ms | 0.48 ms |
| Encode 64 × 64 pixels, 9 × 9 components | 6.4 ms | 2.5 ms |

## Memory: decoding at the displayed size

By default (`resize: NetImageResize.auto`) an image is decoded at its
laid-out size times the device pixel ratio, keeping the aspect ratio and
never enlarging it. A 4000 × 3000 photo shown at 512 × 384 physical
pixels is then decoded to 0.8 MB instead of 48 MB (4 bytes for each
pixel), and decoded images stay in the `ImageCache` instead of being
evicted and reloaded. Sizes are rounded up to steps of 64 pixels so that
small layout changes do not decode again. While a size animates (a `Hero`
flight, an `AnimatedContainer`), a larger decoded variant already in the
`ImageCache` is used, and the image is decoded again only when the size
grows past it.

- When one side is unbounded (for example in a scroll direction), only the
  other side limits the size; when both are, the screen size does.
- `BoxFit.cover` decodes to cover the box; `BoxFit.none` decodes at full
  size.
- `NetImageResize.none` turns this off;
  `NetImageResize.exact(width: ..., height: ...)` sets the size in
  physical pixels. `NetImageProvider` alone uses only explicit sizes.
- The disk cache keeps one original per image; each decoded size is a
  separate entry of Flutter's `ImageCache`, whose size limits apply.

## Caching

| Setting | Default |
| --- | --- |
| Store | Disk with a memory cache in front (web: memory only) |
| Disk size | 200 MB, in the application cache directory |
| Persistent cache on the web (`webPersistentCache`) | No; when enabled, IndexedDB, 50 MB |
| Memory cache | 32 MB (decoded images: Flutter's `ImageCache` settings) |
| Entries unused for this long are removed | 30 days |
| Heuristic freshness with `Last-Modified` | 10%, at most 7 days |
| Heuristic freshness without `Last-Modified` | 7 days |
| Stale images while offline | Yes |
| Continuing interrupted downloads | From 512 KB received, on disk (not on the web); the received part is removed after 24 hours |
| Timeouts (response headers, body idle) | 30 s, 30 s |
| Retries of transient failures | 2 |
| Longest `Retry-After` wait that is retried | 30 s |
| Connections (per host, total) | 6, 12 |
| Conditional requests on the web | No (the browser revalidates) |
| Images loaded with `Authorization` or `Cookie` | Stored and marked (`NetImage.clearAuthorized()` removes them) |
| `Set-Cookie` | Not stored |
| 404 and 410 without explicit freshness | Remembered in memory for 1 minute (a reload requests them again) |
| Disk cache that cannot use its directory | Keeps working in memory, with a warning |
| Decoding | At the displayed size, rounded up to 64 physical pixels |
| Placeholder | After 150 ms (`placeholderDelay`) |
| BlurHash decoded size, decoded images kept in memory | 32 × 32, 200 |
| Fade-in | Only when the image waited for the network, 250 ms |
| Old image kept while a new URL loads | No (`keepOldImageOnUrlChange`) |
| Automatic updates, animations | Yes, yes (`autoUpdate`, `animate`) |
| Kind of cache | Private (the shared mode of `net_cache` is not used) |
| Store encryption | None (set `NetImage.defaultCache` to a `NetCache` with `DiskStore(..., cipher: ...)` from `package:net_cache/io.dart`, or on the web `IndexedDbStore` from `package:net_cache/web.dart`; see [Encryption](https://pub.dev/packages/net_cache#encryption) in the `net_cache` README) |
| Log level | `LogLevel.warning` (expected network errors are not logged) |

**Freshness** (how long an image is used without asking the server) comes
from the server's `Cache-Control` and `Expires` headers; without them,
heuristic freshness applies. **Retention** (how long it stays on disk, and
how much space the cache uses) is separate: stale images stay, so they can
be revalidated with a cheap 304 and shown while offline. See the
[`net_cache` README](https://pub.dev/packages/net_cache) for details.

`mode` chooses the cache: `NetImageMode.disk` (default), `memory` or
`none`. `cache` passes your own `NetCache`, for example a separate
directory and size for avatars. `DiskStore` is in
`package:net_cache/io.dart`: add `net_cache` (`flutter pub add net_cache`)
and import it.

<!-- no-check -->
```dart
import 'package:net_cache/io.dart';

final avatars = NetCache(
  store: DiskStore(avatarDirectory, maxBytes: 20 * 1024 * 1024),
  freshness: FreshnessOptions.images,
  retry: const RetryOptions(maxRetries: 2), // as for the default caches
);
NetImage(url, cache: avatars);
```

`NetImage.defaultCache` and `NetImage.memoryCache` can be replaced, and
`NetImage.createCache()` makes a cache with the settings of the default
cache (given a `client` and no `store`, it keeps images in memory; given
neither, it does not use its `freshness` and `retry` arguments). Replace
them before the first image loads where you can. A cache that `defaultCache`
replaces, or one whose store is not a `MemoryStore` that `memoryCache`
replaces (on disk, in IndexedDB, or a store of your own, also one that keeps
its entries in memory) unless it is the `defaultCache` too, loads no image
any more, and is kept open until the next sign-out. The next
`NetImage.clearAuthorized()` or `NetImage.clearAll()` without a `cache`
clears it as it clears the current one, and then closes it (not one that was
given as the `cache` of an image, which stays the app's), so that a cache
that opens its directory later (the default cache at the next start, for
example) does not give its images of the user who signed out to the next
user. The call returns once it is closed (with calls that overlap, the last
one to end); a cache closed this way loads nothing when it is set or used
again: make a new one. On the web, it is not closed: every sign-out clears
it again. When the new cache uses the directory of the one before, or of one
replaced earlier that is still open (a `DiskStore` there, or the default
store with the same `cacheDirectory`, also by another path to it), that one
is closed at once, as a directory can have one store open only: the clears
of the new one remove what was stored there, and a `DiskStore` (also the
default store) that opens the directory meanwhile waits until that one has
closed (10 seconds at most; then it finds the directory held). Any other
store counts as another directory (on the web, every store: two can share an
IndexedDB database). A store on a directory that a replaced cache still has
cannot use it for as long as the store is open (also once the replaced one
is closed): before the new cache is used, clear the one before through
`NetImage` (`NetImage.clearAuthorized(cache: old)`) and close it. Close a
replaced cache yourself only that way (or, when no other store needs its
directory, leave it open: the next sign-out clears it), as `NetImage` cannot
clear it once it is closed, and logs that at `LogLevel.info`. The widgets
take `NetImage.clearAuthorized(cache: old)` as a sign-out. A cache in memory
(a `MemoryStore`), which keeps nothing for the next start, is let go at once
when `memoryCache` replaces it, with no clear. Used again after a sign-out
(set again, as the `cache` of an image, or as `defaultCache`), it is cleared
before it is used, and a widget with fixed `headers` with credentials that
it had before that clear (also those of the next user) does not load through
it (it shows its `errorBuilder`), as after a clear of the app's (a
`NetImageProvider` used directly with credentials, fixed or from a
`headersBuilder`, that is the first to use it with `cache:` gets an empty
image, and so does `NetImage.precache` with them, which returns false: use a
new cache instead).

When the user signs out, clear a cache of your own through `NetImage`
too: see [Signing out](#signing-out).

## Signing out

Images loaded with an `Authorization` or `Cookie` header are stored and
marked. When the user signs out or switches accounts, call
`NetImage.clearAuthorized()`, so that the next user is not shown the
previous user's images (this section lists the limits). Clear or replace
the credentials first, then remove what you remove yourself, then call
it, and change the screen right after it, with nothing awaited in
between:

```dart
import 'package:net_image/net_image.dart';

String? token;

Future<Map<String, String>> authHeaders() async => {
  if (token != null) 'Authorization': 'Bearer $token',
};

final avatar = NetImage(
  'https://example.com/me/avatar.png',
  headersBuilder: authHeaders,
);

// The cache of the app's own requests (no images), if it has one.
final api = NetCache();

Future<void> signOut() async {
  // 1. The credentials: cleared, or replaced by those of the next user.
  token = null;
  // 2. What you remove yourself: an image that NetImage.put stored for
  //    that user before any request with credentials (see below), and
  //    the responses of your own requests.
  await NetImage.evict('https://example.com/me/avatar.png');
  await api.clearAuthorized();
  // 3. The stored and decoded images of the user who signed out: last.
  await NetImage.clearAuthorized();
  // 4. The screen of the next user, right away.
}
```

When `onCacheError` gets an error whose `incompleteClear` is set, the
sign-out could not remove everything: see
[When a sign-out cannot remove everything](#when-a-sign-out-cannot-remove-everything).

- **Pass credentials that change with the user with `headersBuilder`,
  never in fixed `headers`.** A widget does not send the fixed `headers`
  with credentials that it got before the call (or while it ran) after
  the call, also when they are a key that all users of the app share: see
  below. Fixed `headers` of before the call are still sent after it by a
  `NetImageProvider` used directly (an `Image`, a `DecorationImage`), by a
  widget that a `Hero` flight builds anew (the copy that flies, and the
  hero once it has landed), by a widget made after the call with them (an
  item of a list that scrolls into view, for example), and by a widget whose
  headers change at each build in a new map (a timestamp, a signature).
  Headers that a custom `client` adds itself are not seen by the cache, so
  `clearAuthorized()` would not find those images.
- The sign-out lasts from the call to its end. An image with a
  `headersBuilder`, or with `headers` of an authorized request, that starts
  to load in between sends nothing and does not call its `headersBuilder`:
  no load that starts during the call sends the credentials of the user who
  signs out. A `NetImage` of such an image that is made meanwhile stays on
  its placeholder until the call has ended (also one whose `headersBuilder`
  returns no credentials; one with fixed `headers` with credentials does not
  load after the call either, see below; images without headers load as
  usual, once their cache has removed the responses, except one with the
  same URL and size as an image that waits, which shares that load and waits
  with it), and `NetImage.prefetch` with such `headers` sends nothing and
  returns false. What `NetImage.put` stored without the mark of an
  authorized request, and the call removes (see below), goes from the caches
  at the end of the call: a `NetImage` without headers that shows it
  meanwhile loads again once the call has ended (a listener of a
  `NetImageProvider` used directly keeps what it got).
- The `NetImage` widgets that show or load an image of the user who signs
  out show their placeholder from the call on. They load again after the
  first frame that follows the end of `clearAuthorized()`, with what their
  `headersBuilder` returns then; not those with fixed `headers` with
  credentials of before the end of the call (see below).
- A widget of the user who signed out that is still on screen then loads
  without credentials, when the app cleared them, and may show the error of
  that load (a 401 or a 403): change the screen right after the call (to the
  sign-in screen, for example). When the user switches accounts, give the
  credentials of the next user before the call instead: the widget then
  loads the image of the next user (a widget with fixed `headers` gets those
  of the next user after the call, see below). A widget or a provider that
  may send credentials (it has a `headersBuilder`, or `headers` with
  credentials) does not join a load of the same image whose `headersBuilder`
  returned none: the screen of the next user, made while such a load is in
  progress, loads with its own headers and does not get that error (not with
  a `NetImageProvider` inside a `ResizeImage`: use `resize:` of the provider
  instead). Once that load has ended, its error is stored when the server
  gave it explicit freshness (`Cache-Control: max-age`, for example), and
  the widgets of the next user get it from the cache until it expires, also
  after a retry: send such errors without freshness, or remove them with
  `NetImage.evict`. One made while the `headersBuilder` of that load has not
  returned yet (it waits to read a token, for example) shares that load, and
  may get its error.
- So an app that clears its credentials right after
  `await NetImage.clearAuthorized()`, before it awaits anything else, is
  safe too. One that awaits something else in between (a request to its
  server, for example) is not: its widgets with a `headersBuilder` load
  again with the old credentials, and that image is stored and shown
  again. Clear the credentials first.
- A widget with fixed `headers` with credentials (what the cache's
  `isAuthorized` counts: by default an `Authorization` or `Cookie` header)
  that it got before the end of the call does not load after the call: they
  may be the credentials of the user who signed out. That holds after
  `NetImage.clearAll()` too, also one that the app makes only to free space.
  The same holds after a clear that does not go through `NetImage`, when it
  came after the widget first had them: a sign-out or a clear in another tab
  of the site (see [Signing out on the web](#signing-out-on-the-web)) holds
  them on every cache, as the user may have signed out there, and the app's
  own `clearAuthorized` or `clear` of a cache holds them on that cache, also
  when the widget changes to it after the clear (with `cache:` or `mode:`,
  or a `NetImage.defaultCache` or `NetImage.memoryCache` that replaced the
  one it had), but not on another cache (on the web, it can be every cache:
  see [Signing out on the web](#signing-out-on-the-web)). `NetImage` sees
  the clears of a cache once it has used it (an image loaded through it),
  and those of `NetImage.defaultCache` and `NetImage.memoryCache` from when
  they are made or set: when the app clears its own cache that `NetImage`
  has not used yet and then gives it with `cache:` or sets it as
  `NetImage.defaultCache` or `NetImage.memoryCache`, clear it through
  `NetImage` (`NetImage.clearAuthorized(cache: ...)`). The widget shows its
  `errorBuilder`, with a `NetImageCancelledException` whose `isTransient` is
  false (its placeholder when it has none), shows nothing that it had
  before, and calls no `onError` (it logs why once, at `LogLevel.info`). Its
  retry, `NetImage.retryAll()`, `evict`, `refresh` and a build with headers
  that it had before the call load nothing. It loads as usual once it is
  built with headers that it did not have before, in a new map, or made anew
  after the call: so a widget made after the call with the fixed headers of
  the user who signed out loads with them (an item of a list that scrolls
  into view, a widget built while the route leaves, the `Hero` of the route
  below when the route above is popped with a flight: the copy that flies,
  and the hero once it has landed), and headers that change at each build in
  a new map (a timestamp, a signature) are headers that it did not have. The
  headers that it had before the call are the maps that it got (also one
  that the app changed in place since, and one that held no credentials
  then) and what they held with credentials when the widget saw them (at a
  build, or when it loaded or held its image, also after the call; it keeps
  the first and the last seven different ones: what it had only in between,
  after more than eight, does not count, nor does a value that the app put
  in a map and took out again before the widget saw it), in whatever map
  they come again, also after other headers: give the headers of the next
  user in a new map and leave the old map as it is, or give the widget a
  `key` that changes with the user. Change the screen right after the call.
  With calls that overlap, headers given before the last one has ended do
  not load either. That holds for a key that all users of the app share as
  well: a widget that stays on screen through a sign-out (outside the
  routes, around a nested `Navigator`, in a route under the sign-in screen,
  but not its `Hero`, which a flight back to it builds anew) shows its
  `errorBuilder` until it gets headers that it did not have before, in a new
  map, or is made anew; pass such a key with `headersBuilder` to have it
  load again. When the user switches accounts on the same screen, give a
  widget with fixed `headers` those of the next user after
  `await NetImage.clearAuthorized()`: headers that it gets before the end of
  the call do not load, nor do headers that it had before (to go back to an
  earlier user, give it a `key` that changes with the user). A widget that
  loaded without credentials in between (when the app removed them in place,
  before the call or after it) keeps what that load gave, an error too,
  until it loads again (its retry, `NetImage.retryAll()`, `evict` or
  `refresh`) or is made anew. A widget whose nearest route is leaving (it
  was replaced or popped; it is on screen only while the transition runs)
  does not load again in any case.
- A `NetImageProvider` used directly (an `Image`, a `DecorationImage`,
  `CircleAvatar.backgroundImage`) is not held so: a listener that resolves
  it again after the call (a `DecorationImage` does when it is painted)
  loads with its fixed `headers`. Pass credentials to it with its
  `headersBuilder`, or make it anew with the headers of the next user.
- Apart from a sign-out, a widget that is only built again with other
  `headers` at the same place does not load again, since headers are not
  part of what identifies an image (except one that does not load for its
  `headers` of before a sign-out, above): give it a `key` that changes
  with the user, or give each user's images a `cacheKey` of their own.
- A sign-out empties Flutter's `ImageCache`: every decoded image that it
  keeps, of this package or not (assets too), is decoded again when it is
  needed next. The images that widgets show stay on screen. (With an
  `ImageCache` that is switched off, `maximumSize` 0, one case is not
  covered: a `NetImageProvider` inside a `ResizeImage` whose load was in
  progress at the sign-out; use `resize:` of the provider instead.)
- An image that is still loading for the previous user is given to
  nobody. A listener of a `NetImageProvider` used directly (an `Image`,
  `precacheImage`, a `DecorationImage`) gets an empty image in its place,
  once, with no error: a transparent image of 1 × 1 pixel, which code
  that reads the size of the image sees. Such a listener also keeps an
  image it already had. To show the image of the next user there, make
  the widget anew (a `key` that changes with the user) or use a
  `cacheKey` for each user. `NetImage.precache` returns false for it.
- An image that a widget or a provider that may send credentials (one
  with a `headersBuilder`, or with `headers` that hold credentials)
  loaded goes at the sign-out, also when the cache did not mark it as
  one of an authorized request: a public image too, which is downloaded
  again when it is next needed. An image loaded only by widgets with
  neither stays, and so does one that such a widget loaded with a
  request to the server for which its `headersBuilder` returned no
  credentials (a download or a revalidation). A widget that finds the
  image already decoded, or that shares the load of a widget without
  credentials, loads nothing and does not count.
- `NetImage.put` stores an image as one of an authorized request when
  its URL (or `cacheKey`) counts for the next sign-out: when it was
  requested with credentials since the last call of `clearAuthorized` or
  `clearAll` without `cache` (since the app started, before the first
  such call), by a widget or a provider (`NetImage`, `NetImageProvider`,
  `NetImage.precache`) with `headers` that hold credentials, credentials
  that its `headersBuilder` returned, or the response of a request with
  credentials, or by `NetImage.prefetch` with such `headers`; or when
  such a widget or provider loaded it from the cache since then, as in
  the bullet above. It also keeps the mark of an image of an
  authorized request that it replaces. `clearAuthorized()` then removes
  it, also after the app started again (with `AuthorizedStorage.none`,
  such an image is not stored). Without the mark, `clearAuthorized()`
  removes it too when a widget or a provider that may send credentials
  loaded it since the app started, before the call (a call with `cache`
  removes it from that cache only). What `clearAuthorized()` removes
  that way is written before the call returns, unless the store can
  neither write its index nor delete the files (see `clearAuthorized` of
  `NetCache`).
- That leaves the images that the app stores with `NetImage.put` for a user
  before any request with credentials for their URL, and that no such widget
  loaded since the app started: `NetImage` keeps that record in memory only,
  so a load before the app started again does not count, nor does one that
  finds the image decoded, or shares the load of a widget without
  credentials. Remove them when that user signs out: with `NetImage.evict`
  (with `cache:` for an image in a cache of your own), once the credentials
  are replaced, and before `clearAuthorized()` (as in the example above). A
  widget that still shows the image loads it again then, with the headers
  that it has at that time (what its `headersBuilder` returns then), and
  goes on showing it until the new image or an error arrives, or until its
  placeholder shows (after `placeholderDelay`). What a widget with
  credentials loads so counts for the call that follows, which removes it.
  Or give each user's images a `cacheKey` of their own. `evict` leaves the
  write of the removal to the store (within a second with the default disk
  cache); `flush()` on the cache writes it at once.

Decoded images are kept by URL (or `cacheKey`), not by headers: widgets
that show the same URL at the same time share one image. An app that
shows images of several users at once, from URLs that answer differently
for each user, gives each user's images a `cacheKey` of their own.
Without `cache`, `clearAuthorized()` removes the responses of authorized
requests from the default caches and from the other caches that images
were loaded through since the app started; `clearAuthorized(cache: ...)`
removes them from that cache only (on the web, the disk caches that
`NetImage` makes share a database, and a clear of one is a clear of them
all: see [Signing out on the web](#signing-out-on-the-web)). The decoded
images of authorized requests go whatever cache they came from.

A cache of your own (see [Caching](#caching)) that no image was loaded
through yet (right after a start, or one that was made anew) is not known
to `NetImage`, so pass each cache of your own as well:

<!-- no-check -->
```dart
await NetImage.clearAuthorized(cache: avatars);
await NetImage.clearAuthorized();
```

Pass the caches of your own first: a call with `cache` removes the
images that `NetImage.put` stored under the URLs that were loaded with
credentials from that cache only, and keeps those URLs for the call
without `cache`, which removes such images from the default caches and
from the caches that it knows, and then forgets the URLs. A cache of
your own that it does not know (one made anew) keeps those images when
its call comes after.

Clear such a cache through `NetImage` (`clearAuthorized(cache: ...)`,
`clearAll(cache: ...)`), not with its own `clearAuthorized`: that one does
not remove what `NetImage.put` stored under the URLs that were loaded with
credentials. After its own `clear` or `clearAuthorized`, `NetImage` drops
the decoded images once the cache has removed, and an image of an authorized
request that was loading then is shown to nobody. A `NetImage` with fixed
`headers` with credentials that it had before the clear does not load with
them through that cache, as after a sign-out (see above): after a `clear()`
of a cache that images load through, also one that the app makes only to
free space, such a widget on screen shows its `errorBuilder` (its
placeholder when it has none) until it gets headers that it did not have
before, in a new map, or is made anew.

`NetImage.clearAll()` does the same for the images of authorized requests,
also in those other caches, besides removing every other image of the
default caches (whose widgets load again at once, unless they have a
`headersBuilder`: those load again after the frame as well; not one with
fixed `headers` with credentials, see above). When a cache cannot be
cleared, it throws that failure once the other caches are done (for one
that `NetImage` made, `onCacheError` gets it as well, as the
`NetCacheStoreException` below); the images of authorized requests are
removed from every cache all the same. When the widgets could not be told
first (for example, in debug mode, a call during a build that the dartdoc of
`NetImage.clearAuthorized` describes), that failure is thrown instead, and
the one of the cache is logged.

The default disk cache has no `cipher`: after
`NetImage.clearAuthorized()`, its index file still holds the URLs (with
their query) of the images that it removed, without the images, until it
writes that file anew (`NetImage.clearAll()` does). See
[More about the call](https://pub.dev/packages/net_cache#more-about-the-call)
in the `net_cache` README. To keep the URLs out of that file, set
`NetImage.defaultCache` to a cache whose store has a `cipher` (Store
encryption in [Caching](#caching)), before the first image loads.

`NetImage.evict`, `refresh` and `put` are for one image that changed, and
are no sign-out by themselves: they load the widgets showing it again at
once, with the headers they have (not one that does not load for its fixed
`headers` of before a sign-out, see above).

### When a sign-out cannot remove everything

When a sign-out cannot remove everything (the disk refuses a delete, for
example), `NetImage.clearAuthorized()` and `NetImage.clearAll()` still
return, and `onCacheError` of `NetImage.configure` gets a
`NetCacheStoreException` whose `incompleteClear` is set before they do.
(Files that the disk cache no longer lists, from which no image can come
back, can reach `onCacheError` without `incompleteClear`, or not at all:
the disk cache deletes them when it next opens.) The cache handles what is
left by itself: it does not show it while the app runs, and tries again to
remove it at its next flush, sign-out and close. When the app ends before
that, the default disk cache removes the images of that sign-out again
when it next opens: it keeps a file `pending-clear` in its directory until
the removal is written. The app has to act only where that file does not
reach:

- The disk cache works in memory at the sign-out
  (`NetImage.isDiskAvailable()` is false after the call): the images that
  earlier runs stored on the disk can stay there (see [Notes](#notes)).
- On the web with `webPersistentCache`: the database of the browser keeps
  no such file.

There, note it in storage of your own that outlasts a restart, with the
scope of the error. At the next start where `NetImage.isDiskAvailable()`
is true, before an image loads, while a note is left, call once, chosen
by the scope noted: `NetImage.clearAll()` when it was
`CacheClearScope.all`, `NetImage.clearAuthorized()` otherwise. That scope
comes, for example, when the images that `NetImage.put` stored without the
mark of an authorized request could not be removed: the record of the
loads that made them count is in memory only (see above), so a
`NetImage.clearAuthorized()` of the next start would not find them.
`NetImage.clearAll()` removes the public images of the default caches as
well: they are downloaded again where they are shown next. Clear the note
once such a call gets no such error:

```dart
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:net_image/net_image.dart';

/// The widest scope of what the last sign-out could not remove.
CacheClearScope? notRemoved;

void main() {
  NetImage.configure(
    onCacheError: (error, stackTrace) {
      if (error is NetCacheStoreException) {
        if (error.incompleteClear case final scope?) {
          if (notRemoved != CacheClearScope.all) notRemoved = scope;
        }
      }
    },
  );
  runApp(const SizedBox());
}

Future<void> signOut() async {
  // First clear or replace the credentials of the user who signs out.
  notRemoved = null;
  await NetImage.clearAuthorized();
  if (notRemoved != null && (kIsWeb || !await NetImage.isDiskAvailable())) {
    // Note notRemoved in storage that outlasts a restart.
  }
}

/// At the next start where NetImage.isDiskAvailable() is true, before an
/// image loads, while a scope is noted: one call, chosen by that scope.
Future<void> removeWhatWasLeft(CacheClearScope noted) async {
  notRemoved = null;
  try {
    if (noted == CacheClearScope.all) {
      // Removes the public images too: they are downloaded again.
      await NetImage.clearAll();
    } else {
      await NetImage.clearAuthorized();
    }
  } on Object {
    // A cache that could not be cleared: keep the note.
    return;
  }
  if (notRemoved == null) {
    // Clear the note.
  }
}
```

The file cannot help either when the store could not write it and the
app ends before the removal is written, or after a power loss right after
the call: see Signing out in the
[`net_cache` README](https://pub.dev/packages/net_cache#signing-out).

### Signing out on the web

On the web, the browser keeps an HTTP cache of its own, which a sign-out
does not empty: an image that it stored for the previous user can come
from it for the next one. Have the server send `Vary: Authorization` or
`Cache-Control: no-store` with the images that differ by user.

With `webPersistentCache`, the tabs of the site share the stored images,
and a sign-out reaches every tab: `NetImage.clearAuthorized()` in one tab
also removes the images of authorized requests that the other tabs
stored, and tells the other open tabs of the site (see On the web in the
[`net_cache` README](https://pub.dev/packages/net_cache#on-the-web)).
An image that `NetImage.put` stored without the mark of an authorized
request is removed only when the tab that calls counts it (see above):
not when only another tab loaded it with credentials (each tab keeps
that record in its memory), and another tab that holds it in its memory
can still show it after the call. So in each tab, when the user signs
out (in that tab or in another one, which the app learns of in its own
way), remove the images that the app stored with `put` for that user,
with `NetImage.evict`; or call `put` only once the tab has requested
that URL with credentials: the image then has the mark, and a sign-out
in any tab removes it.

```dart
import 'package:net_image/net_image.dart';

/// The URLs of the images that the app stores with put for the user.
List<String> imagesPutForUser() => ['https://example.com/me/avatar.png'];

/// In each tab, when the user signs out (in this tab or in another one),
/// once the credentials are cleared.
Future<void> signedOut() async {
  for (final url in imagesPutForUser()) {
    await NetImage.evict(url);
  }
  await NetImage.clearAuthorized();
}
```

Once the cache of another tab has removed, that tab empties Flutter's
`ImageCache`, and its widgets that show an image that the cache stored for
an authorized request show it no more and load again after the next frame;
`NetImage.clearAll()` does the same with every image. Until the message
reaches a tab (or where the browser gives no `BroadcastChannel`), it can
still show what it holds in memory. The same happens in a tab whose app
calls `clearAuthorized` or `clear` itself on a cache that images load
through, instead of `NetImage.clearAuthorized()` or `NetImage.clearAll()`.
In both, a widget with fixed `headers` with credentials of before that
removal does not load again (see above). The disk caches that `NetImage`
makes on the web (the default one, one that `NetImage.defaultCache`
replaced, and those of `NetImage.createCache()`) share one database: a clear
of one, also through `NetImage` with `cache:`, is a clear of them all.
Another of them that is open, and whose clears `NetImage` sees (one that it
has used, or a replaced default one that it keeps), takes it as one of
another tab: the app's own `clearAuthorized` or `clear` of one of them then
holds those headers on every cache (with the default cache alone, on that
cache only). A cache of your own with an `IndexedDbStore` of its own (any
`name` but `net_image`) is apart from them. An image of an authorized
request that the cache did not store (`Cache-Control: no-store`, or any with
a cache of `AuthorizedStorage.none`) stays on screen after such a removal of
the images of authorized requests (a `clearAuthorized`, not a `clear`): when
the user signed out in another tab, call `NetImage.clearAuthorized()` in
this tab too.

An image that the browser shows itself (an `<img>` element: see
[On the web](#on-the-web)) is fetched by the browser, with its cookies
and none of the app's headers: like cache management, a sign-out does
not apply to it.

## When an image changes on the server

Either give the new image a new URL (the old one can then be cached
forever), or have the server send `Cache-Control: no-cache` with an `ETag`
so every use is revalidated cheaply. An image sent with `no-cache` (or
`must-revalidate`) is not shown from the cache when the server cannot be
reached, since it must be revalidated first, even with `stale-if-error`;
for an image that should still show offline, send `max-age=0` with the
`ETag` instead (see "Offline" in the
[`net_cache` README](https://pub.dev/packages/net_cache#network-behavior)).

- `autoUpdate` (on by default) switches a shown image to the new content
  when its cache entry is updated, for example by a background
  revalidation (`stale-while-revalidate`).
- `NetImage.refresh(url)` asks the server without removing the image;
  shown images change if the content did.
- `NetImage.evict(url)` removes the image from the disk and memory caches
  and every decoded size from the `ImageCache`, and reloads shown images.
  A cache that closes right after the call, also when the call is not
  waited for (the setter of `NetImage.defaultCache` closes the one that it
  replaces when the new one has its directory), removes the image before
  it closes (see `close` in `net_cache`).
- `NetImage.clearAll()` removes everything (and treats the images of
  authorized requests as `NetImage.clearAuthorized()` does: see
  [Signing out](#signing-out)).

## Errors and retries

- Transient failures (network errors, timeouts, 408, 429, 500, 502, 503,
  504) are retried twice with backoff; 404 and other client errors are
  not.
- A response other than 2xx is never decoded.
- When a stored image cannot be decoded, it is removed and downloaded once
  more; if the downloaded image cannot be decoded either, the error is
  shown.
- Failed images are not kept in the `ImageCache`. A widget made anew (one
  that scrolls back into view, for example), the `retry` callback or
  `NetImage.retryAll()` (for example from pull-to-refresh) loads them again;
  a build of the same widget with the same URL does not. When the app
  returns from the background, failed images on screen are retried once (not
  a widget that does not load for its fixed `headers` of before a sign-out:
  see [Signing out](#signing-out)). A 404 or 410 without explicit freshness
  is remembered for a minute: within it, a widget made anew gets that error
  without a request, and a reload (the `retry` callback,
  `NetImage.retryAll()`, `evict` or `refresh`, the retry when the app
  returns from the background) requests it again.
- A failed load goes to `onError` of `NetImage.configure` (and of the
  widget). The errors of the default caches that fail no load go to
  `onCacheError` (see [App-wide settings](#app-wide-settings)).

## Network use

- When a `NetImage` is disposed and no other widget waits for the same
  image, its download is cancelled, and a queued request is dropped. Fast
  scrolling therefore does not delay the images on screen.
- Loading, the download too, is deferred while scrolling fast.
- Images with the same URL share one download.

## Prefetching and uploads

```dart
// Download into the disk cache only.
await NetImage.prefetch('https://example.com/next.jpg');
// Download and decode, so the image appears in the first frame.
await NetImage.precache(context, 'https://example.com/next.jpg');
// Store bytes you just uploaded, so they are not downloaded again.
await NetImage.put(
  'https://example.com/avatar.png',
  [/* bytes */],
  freshFor: const Duration(days: 30),
  contentType: 'image/png',
);
```

`prefetch` returns `true` when the request succeeded or a fresh image
was already stored (also for a response that may not be stored, such as
`no-store`), and `false` when it failed; it never throws, so it can be
called without `await`. Failures go to the `onError` of `NetImage.configure`
and to the log.

`put` needs `freshFor`, since there are no server headers to tell how
long the image stays valid; `Duration.zero` stores it but asks the server
before each use. `etag` and `lastModified` (for example from the upload
response) make that a cheap revalidation. `NetImage` widgets showing the
same URL switch to the new image. For an image of one user, see
[Signing out](#signing-out): `put` marks it as one when its URL was
requested with credentials.

## Signed URLs and cloud storage

```dart
final image = NetImage.resolve(
  cacheKey: 'avatars/42',
  resolveUrl: () async => Uri.parse('https://storage.example.com/a?token=1'),
);
```

The image is stored under `cacheKey`; `resolveUrl` is called only when the
network is needed, so a fresh image never waits for a new download URL.

A token in a URL is not a credential for `NetImage.clearAuthorized()`,
which leaves such an image: when it differs by user, give each user's
images a `cacheKey` of their own, or remove them with `NetImage.evict`
(with `cache:` for a cache of your own) when the user signs out, once no
widget shows them any more.

## App-wide settings

Network and cache settings are set once, before `runApp`. All are
optional:

```dart
NetImage.configure(
  diskCacheBytes: 500 * 1024 * 1024,
  memoryCacheBytes: 64 * 1024 * 1024,
  maxRetries: 3,
  logLevel: LogLevel.error,
  onError: (error) => debugPrint('Image failed: $error'),
);
```

`client`, `maxRetries`, logging, `onError` and `formats` apply to later
loads. `onCacheError` gets the errors that fail no load (a failed write to
the disk, for example) of the caches that `NetImage` makes (the default
caches, and one that `NetImage.createCache()` makes without arguments; not a
cache that the app makes otherwise), from then on, also of caches that exist
already; they are logged as well. `cacheDirectory`, the sizes and
`webPersistentCache` apply only before the first image loads; after that
they are ignored with a warning (to replace a default cache then, see
[Caching](#caching)).

Logging uses the levels and records of `net_cache`: `onLog` receives a
`NetLogRecord` with the level, message, package name, time, error and
stack trace. The default caches log through the same settings, with the
package name `net_cache`. Expected network errors are logged at `info`,
so the default level (`warning`) does not show them.

Display settings are set with `NetImageDefaults` around the app (or a
subtree), or with `NetImage.defaults`:

```dart
final app = NetImageDefaults(
  data: NetImageDefaultsData(
    placeholder: const ColoredBox(color: Color(0x11000000)),
    fadeInDuration: const Duration(milliseconds: 150),
  ),
  child: const MaterialApp(home: Placeholder()),
);
```

The arguments of a `NetImage` win over `NetImageDefaults`, which wins over
`NetImage.defaults`.

To send image requests through the native HTTP clients, use
[`net_http`](https://pub.dev/packages/net_http):

<!-- no-check -->
```dart
NetImage.configure(client: nativeHttpClient());
```

## SVG and other formats

`NetImage` shows the formats the platform decodes (JPEG, PNG, GIF, WebP,
BMP, and HEIC where the platform supports it). Other formats are added
with `NetImage.configure(formats: [...])`. For SVG, add
[`net_svg`](https://pub.dev/packages/net_svg) and register its format
before `runApp`:

<!-- no-check -->
```dart
NetImage.configure(formats: [svgFormat]);
```

Then `NetImage(url)` and `NetImageProvider(url)` show SVG responses as
well, detected by `Content-Type` and content. Without it, an SVG response
fails with a `NetImageDecodeException` that says how to add it.

Settings of one image for a format go in `formatOptions`, which
`NetImage` and `NetImageProvider` both take and which are part of the
image's key. Each format reads only its own type:

<!-- no-check -->
```dart
NetImage(url, formatOptions: const [SvgOptions(currentColor: Colors.blue)])
```

A format implements `NetImageFormat`: it tells whether a response is in
the format (from its `Content-Type`, its first 4 KB and its URL), and
parses the body, with the image's `formatOptions`, into a
`ParsedNetImage`, which builds a widget and rasterizes itself for
`NetImageProvider`. Parsed images are kept in memory, so they show in the
first frame when displayed again; `evict`, `clearAll`, `clearAuthorized`
and updates drop them like decoded images. Settings of a format's own
are subclasses of `NetImageFormatOptions` with `==` and `hashCode`.

An AVIF or HEIC image that the platform cannot decode fails with a
`NetImageDecodeException` that says so. It is not downloaded again, and
stays stored, since another download would give the same result.

## On the web

- Images are fetched with `http` (the browser's `fetch`), so headers,
  resized decoding, progress and errors work as on other platforms.
- When CORS does not allow reading an image, it is shown with an HTML
  `<img>` element instead (`webFallback: NetImageWebFallback.auto`).
  Headers, resized decoding and cache management do not apply to such
  images; errors still reach `errorBuilder`. `NetImageWebFallback.never`
  and `always` change this.
- The browser turns 304 responses into 200 responses, so `revalidated` is
  not always reported. An image whose new body is the same as the stored
  one is not decoded again.
- By default the cache is in memory, and the browser's HTTP cache keeps
  images across visits. One line keeps them in IndexedDB instead, so that
  they survive reloads even when the server's `Cache-Control` is short or
  missing:

  ```dart
  NetImage.configure(webPersistentCache: true);
  ```

  The cache then holds up to 50 MB (`diskCacheBytes`), or less when the
  browser grants less, and `NetImageMode.disk` becomes the default mode.
  Tabs of the same site share it, without following each other's changes
  while open, except a sign-out or a clear, which reaches every open tab
  (see [Signing out](#signing-out): not every image that `NetImage.put`
  stored). When the browser gives no IndexedDB (in some private windows,
  or when storage is blocked), it works in memory, with a warning. Call
  it before the first image loads.

## Notes

- The disk cache lives in the application cache directory, which the
  operating system may clear when space is low.
- Each isolate needs its own cache; the default disk cache is for the main
  isolate. Another isolate needs a cache in another directory: on Android,
  iOS, macOS and Linux the file lock cannot tell isolates of one app apart.
- When the disk cache cannot use its directory, images keep loading with
  a memory cache, and a warning is logged. `NetImage.isDiskAvailable()`
  tells whether the disk is in use.
- When the disk cache could not be used since the app started,
  `NetImage.clearAuthorized()` and `NetImage.clearAll()` remove the images
  of this run, and delete those that earlier runs stored on the disk when
  the directory can be used at that moment (the cache keeps working in
  memory). Otherwise those stay, a warning is logged, and the cache
  tries again at the next of these calls and when it closes; a start
  that can use the disk finds them. A default disk cache that is first
  used before a binding of Flutter exists, without a `cacheDirectory`
  from `NetImage.configure`, does not find its directory where the lookup
  needs the binding (in a test, for example): it works in memory until a
  binding exists, and then (from an operation at most 0.1 s later) uses
  the disk. When one of these calls came meanwhile, it first empties the
  directory, also when it closes before it used the disk. When the
  lookup fails where a binding exists, for another reason than a
  platform that gives no such directory (a `PlatformException`, for
  example), the cache works in memory as well: each of these calls looks
  for the directory again and removes the images there when it finds it,
  and `onCacheError` gets an `incompleteClear` when it does not (the
  directory is then emptied once it is found, also when the cache
  closes).
  `NetImage.isDiskAvailable()` tells whether the disk is in use. When it
  is false after a sign-out that `onCacheError` got an `incompleteClear`
  for, the app has to note that in storage of its own that outlasts a
  restart, and to call `NetImage.clearAuthorized()` (or
  `NetImage.clearAll()`, when the scope of the error was
  `CacheClearScope.all`) at the next start where it is true, before it
  shows an image (see [Signing out](#signing-out)). On the web without
  `webPersistentCache`, nothing is stored on a disk, and
  `NetImage.isDiskAvailable()` is false.
- During development on Windows, a hot restart can leave the old isolate
  holding the lock of the disk cache, so the default cache works in memory
  until the app is restarted.

## Testing

`package:net_image/testing.dart` replaces the network and every cache with
one line. Decoding needs real time, which widget tests do not give by
default, so let it run with `tester.runAsync` (the example uses
[`material_ui`](https://pub.dev/packages/material_ui), as apps that
`flutter create` makes do; an app without it adds it with
`flutter pub add material_ui`):

<!-- no-check -->
```dart
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';

Future<void> loadImages(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: 10)));
  }
  await tester.pump();
}

void main() {
  late FakeNetImage images;

  setUp(() {
    images = FakeNetImage()
      ..image('https://example.com/a.png') // A 1 × 1 PNG.
      ..image('https://example.com/b.png',
          bytes: FakeNetImage.solidPng(400, 200))
      ..status('https://example.com/missing.png', 404);
    NetImage.debugOverride = images;
  });

  tearDown(() => NetImage.debugOverride = null);

  testWidgets('shows the image', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: NetImage('https://example.com/a.png'),
    ));
    await loadImages(tester);
    expect(find.byType(RawImage), findsOneWidget);
    await tester.pumpAndSettle(); // Finishes: no timers are left.
  });

  testWidgets('shows the error widget', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: NetImage(
        'https://example.com/missing.png',
        errorBuilder: (context, error, retry) => const Text('failed'),
      ),
    ));
    await loadImages(tester);
    expect(find.text('failed'), findsOneWidget);
  });

  testWidgets('shows the placeholder', (tester) async {
    images.pending('https://example.com/a.png', Completer<FakeResponse>().future);
    await tester.pumpWidget(const MaterialApp(
      home: NetImage('https://example.com/a.png', placeholder: Text('...')),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('...'), findsOneWidget);
  });
}
```

A test that gives `NetImage` a cache with a fake client of its own (a
`MockClient` of `package:http`, for example) which sends an image of
512 KB or more in one chunk does one of two things, since the cache
stores such a chunk in slices on timers: it calls
`runCacheWorkWithoutTimers` in `setUp` and `runCacheWorkWithTimers` in
`tearDown` (both in `package:net_image/testing.dart`), or it adds
`await tester.pump(Duration.zero);` (or `pumpAndSettle()`) once the image
is loaded. Testing in the README of `net_cache` has the details.
`FakeNetImage` sends images in parts, as a network does, and needs
neither (with `chunkedImage`, which sends the parts you ask for, keep
each part under 512 KB).

A test that signs out, or that calls `clearAuthorized` of a cache
itself, is one more case. `NetImage.clearAuthorized()` and such a call
go through the entries in slices, which can return to the event loop on
such a timer (as a rule with many images, now and then with a few): the
test calls `runCacheWorkWithoutTimers`, or it starts the call, pumps
(`await tester.pump(Duration.zero);`) and then awaits it. A test without
`FakeNetImage` passes its own cache to the call
(`clearAuthorized(cache: ...)`): without `cache`, the call opens the
default disk cache, which a test with a fake clock cannot do.

`FakeNetImage` also has `chunkedImage` (for progress), `networkError`,
`offline`, `requests(url)`, and `network` and `clock` for finer control.

## Maintenance

The package supports the Flutter versions listed under Requirements and is
tested on stable and beta. Changes are listed in the
[changelog](CHANGELOG.md); versions follow semantic versioning.

## License

MIT
