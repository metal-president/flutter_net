## 0.2.1

This version fixes more cases in which an image of a user who had signed
out (`NetImage.clearAuthorized`, `NetImage.clearAll`) was shown again,
also at the next start of the app: see below and the CHANGELOG of
`net_cache` 0.2.1. Most of them are in 0.2.0 and 0.1.0 too: move to this
version.

- Requires `net_cache` 0.2.1, and `http` 1.7.0 (see the CHANGELOG of
  `net_cache` 0.2.1).
- A `NetImage` with fixed `headers` with credentials (those that its cache's
  `isAuthorized` counts) that it got before the end of a
  `NetImage.clearAuthorized` or `NetImage.clearAll` no longer loads after
  the call, nor after a `clearAuthorized` or `clear` that another tab of the
  site made (which counts as a sign-out: the user may have signed out
  there), nor after one that the app made itself, after the widget first had
  those headers, of the cache that it has them with (also one that it
  changes to after the clear, such as one set as, or made by,
  `NetImage.defaultCache` or `NetImage.memoryCache` before the clear, or
  another once `NetImage` had used it: see "Signing out" in the README): it
  shows its `errorBuilder`, with a `NetImageCancelledException` whose
  `isTransient` is false (its placeholder when it has none), shows nothing
  that it had before, calls no `onError`, and loads once it is built with
  headers that it did not have before (in a new map) or made anew. Before
  (also in 0.2.0), such a widget that was still on screen after the call,
  for example while the app awaited `NetImage.evict` before it changed the
  screen, as the README showed, fetched the images of the user who signed
  out again with that user's credentials: they were stored and decoded, and
  the widgets of the next user with the same URLs showed them (also after
  the app started again, when the server sent no `Vary: Authorization`). The
  example of "Signing out" in the README now removes what the app removes
  itself (`NetImage.evict`, the app's own caches) before the call, and
  changes the screen right after it.
- Code that passes credentials in fixed `headers` of a `NetImage` that stays
  on screen through a sign-out, also a key that all users of the app share:
  that widget no longer loads again after the call with the same headers,
  and shows its `errorBuilder` until it gets headers that it did not have
  before the call (in a new map: a map that it had counts, also when the app
  changed it in place or it held no credentials then, and so does what such
  a map held when the widget saw it, in any map) or is made anew; the
  `isTransient` of its `NetImageCancelledException` is false (it was always
  true before). Pass such headers with `headersBuilder`. When the user
  switches accounts on the same screen, give such a widget the headers of
  the next user after the call returns: headers that it gets before the end
  of the call do not load, nor do headers that it had before (to go back to
  an earlier user, give it a `key` that changes with the user). A `clear()`
  of a cache that images load through, also one that the app makes only to
  free space, does the same: such a widget on screen then shows its
  `errorBuilder`. A `NetImageProvider` used directly is not held so (see
  "Signing out" in the README).
- A cache whose own `isAuthorized` compares header names with their case
  (`headers.containsKey('X-Api-Key')`, or a name compared as it is written)
  now holds and waits as the default one does: a `NetImage` with such fixed
  headers does not load after a sign-out, and a load, a `NetImage.prefetch`
  or a `headersBuilder` with them sends nothing while
  `NetImage.clearAuthorized` runs. From a `NetImage`, that `isAuthorized`
  gets the headers with the names as they were given, in a map that finds
  them in any case (as the cache gives it those of a request), and that it
  cannot change (one that changes it fails such a load, which sends
  nothing); headers that give a name again in another case count as
  credentials when they do with either value. Before (also in 0.2.0), it got
  the names in lower case, in a plain map: such a test found no credentials
  there, so that a load with those headers that started during a
  `NetImage.clearAuthorized` sent the credentials of the user who signed
  out.
- A default cache that setting `NetImage.defaultCache` replaced, or one
  whose store is not a `MemoryStore` (on disk, in IndexedDB, or a store of
  the app's own, also one in memory) that `NetImage.memoryCache` replaced
  (unless it is the default cache too), is now kept open, and loads no
  image, until the next `NetImage.clearAuthorized()` or
  `NetImage.clearAll()` without a `cache`, which clears it as it clears the
  current one, then closes it, and returns once it is closed (with calls
  that overlap, the last one to end; one whose clear throws stays open for
  the next call, and so does one that was given as the `cache` of an image;
  a cache closed this way loads nothing when it is set or used again; on the
  web, none is closed: every sign-out clears it again). Before (also in
  0.2.0 and 0.1.0), the setter closed it without a clear
  (`NetImage.memoryCache` let it go): what it had stored for the user who
  signed out stayed in its directory, and a cache that opened that directory
  later (the default cache at the next start, for example) gave it to the
  next user. When the new cache uses the directory of the one before, or of
  one replaced earlier that is kept (a `DiskStore` there, or the default
  store with the same `cacheDirectory`), that one is closed at once, and the
  clears of the new one remove what it stored there (the setter resolves the
  paths to tell, which can stop the isolate when a name on the way to the
  directory is not UTF-8). A new default cache that `NetImage` made
  (`NetImage.createCache()`) that cannot have its directory, as a replaced
  one that is kept has it, says why and what to do, in the log and to
  `onCacheError`. A replaced cache that the app closes itself is no longer
  cleared: clear it through `NetImage` first (see "Caching" in the README).
  A cache in memory that `NetImage.memoryCache` replaced, which is still let
  go without a clear, is cleared when it is used again after a sign-out (set
  again, as the `cache` of an image, or as `NetImage.defaultCache`), before
  it is used; before, it gave what it kept for the user who signed out to
  the next user. A widget with fixed `headers` with credentials that it had
  before that clear (also those of the next user) does not load through that
  cache, as after a clear of the app's, and a `NetImageProvider` used
  directly with credentials that is the first to use it as its `cache` gets
  an empty image (`NetImage.precache` with them returns false): use a new
  cache instead.
- A cache that opens the directory of a cache that setting
  `NetImage.defaultCache` or `NetImage.memoryCache` closed (the new one uses
  that directory) can use it without awaiting anything: since `net_cache`
  0.2.1, a `DiskStore` (also the default store) that opens a directory that
  a store of the same isolate is closing waits for that close (10 seconds at
  most; also after replacements one after the other), and the `close` of the
  cache that was replaced waits for the close that the setter started.
  Before, the new cache found the directory held, and worked in memory or
  threw.
- The default disk cache, first used before a binding of Flutter exists
  and without a `cacheDirectory` from `NetImage.configure`, works in
  memory only until a binding exists, where the lookup of its directory
  needs one: then it uses the disk. When `NetImage.clearAuthorized` or
  `NetImage.clearAll` came meanwhile, it first empties the directory, so
  that the images that earlier runs stored there for the user who signed
  out are not shown. Before, it worked in memory for the rest of the run,
  and left those images on the disk.
- When the lookup of the directory of the default disk cache fails
  where a binding exists, only a failure that tells that the platform
  gives no such directory (`MissingPluginException`,
  `MissingPlatformDirectoryException`) means that nothing is stored
  there. After another one (a `PlatformException`, for example),
  `NetImage.clearAuthorized` and `NetImage.clearAll` look for the
  directory again and remove the images there, and tell an
  `incompleteClear` when they still cannot find it; the directory is then
  emptied once it is found. Before, they removed nothing there and told
  nothing.
- `NetImage.clearAuthorized` still counts, in what it returns, a
  response of an authorized request that a cache could not remove
  (`NetCache.clearAuthorized` no longer does, since `net_cache` 0.2.1).
- When the disk cache could not be used since the app started,
  `NetImage.clearAuthorized` and `NetImage.clearAll` delete what earlier
  runs stored on the disk if the directory can be used at that moment
  (see `net_cache` 0.2.1).
- The default disk cache removes again, when it next opens, the images
  of a `NetImage.clearAuthorized` or `NetImage.clearAll` whose removal was
  not written when the app ended (the file `pending-clear` of `net_cache`
  0.2.1).
- During `NetImage.clearAuthorized` and `NetImage.clearAll`, an image
  without headers (or with headers without credentials), and
  `NetImage.prefetch` of one, still loads meanwhile, but its cache now
  reads nothing of its store before it has removed the responses (see
  `net_cache` 0.2.1): until then, the image stays on its placeholder.
  What `NetImage.put` stored without the mark of an authorized request,
  and the call removes, goes from the caches at the end of the call: a
  `NetImage` without headers that shows it meanwhile loads again then.
- `NetImage.clearAuthorized` and `NetImage.clearAll` ask every cache
  that they clear in the turn of the call: the default caches, and the
  caches of the app's own that images were loaded through (`clearAll`
  also starts to empty the default caches in that turn). A cache of the
  app's own that an image is first loaded through while the call runs is
  asked as soon as it is, before that image reads it, and so is a cache
  set as `NetImage.defaultCache` or `NetImage.memoryCache` while a call
  without `cache` runs, once set (it can use the directory of the cache
  that it replaces), or while a call with `cache` runs, when it has the
  directory of that cache, or of one asked so since, and closes that one or
  finds it closed; so is a default cache that NetImage makes, or one of the
  app's own that an image is first loaded through, when it has the directory
  of such a cache that is closed. So a request that starts through one of
  them after the call (an image without credentials, or a request of the
  app) waits for its removal, and one that the app closes while the call
  runs still loses its responses of authorized requests (`close` waits for
  the removal), unless its store had not opened yet and another cache opens
  that directory first (one that the app uses itself, not through NetImage,
  or one that NetImage made, was given or loaded an image through before it
  was closed). Before, the caches were asked one after the other, those of
  the app's own once the default ones were done, and one first used or set
  while the call ran was not asked: a request through one of them meanwhile
  could get the response of the user who signed out.
- `NetImage.clearAuthorized` and `NetImage.clearAll` remove what
  `NetImage.put` stored under the URL of an image that was loaded with
  credentials also once that image is no longer shown or in memory, and
  also when a call with `cache` came before: such a call removes it from
  that cache only, and no longer makes the next call without `cache`
  forget that URL (pass the caches of your own first: the call without
  `cache` forgets the URL once done, and a cache of your own made anew,
  which it does not know, would keep the image). A
  `NetImage.prefetch` with the headers of an authorized request now
  counts as such a load too. Before, such an image could stay in the
  default caches and be shown to the next user. That removal is part of
  the sign-out (`removeWhere` with `forSignOut` of `net_cache` 0.2.1):
  it is written before the call returns, and when a `close` of the cache
  does not wait longer for it, or the cache cannot remove the image, the
  `onError` of the cache gets an `incompleteClear`, and the next start
  empties a disk cache; while the app runs, the cache does not return
  the images that this removal was for (on the web: in this tab), unless
  it stores one in its place (such as one of the next user), and removes
  them again at its next flush, sign-out and close.
- `NetImage.put` stores an image as one of an authorized request (see
  `put` of `NetCache` 0.2.1) when its URL was requested with credentials
  since the last `NetImage.clearAuthorized` or `NetImage.clearAll`
  without `cache`, or got from the cache by a widget or a provider that
  may send credentials since then (see below), and keeps the mark of one
  that it replaces: `clearAuthorized` removes it, also after the app
  started again. Before, it was never marked, and an app that started
  again kept it after a sign-out.
- `NetImage.clearAuthorized` and `NetImage.clearAll` also remove an
  image that a widget or a provider that may send credentials (a
  `headersBuilder`, or `headers` with credentials) got from the cache
  without the mark of an authorized request, such as one that
  `NetImage.put` stored: its decoded image goes, its widgets load again,
  and what is stored under its key goes. A public image shown so goes as
  well, and is downloaded again when it is next needed; one shown only
  by widgets without credentials stays, as does one revalidated with no
  credentials from the `headersBuilder` (a widget that finds the image
  already decoded, or shares the load of a widget without credentials,
  loads nothing and does not count). Before, such a widget kept showing
  the image that `put` stored for the user who signed out, and the cache
  kept it.
- With `webPersistentCache`, a sign-out in another tab of the site
  (`NetImage.clearAuthorized` or `NetImage.clearAll` there) reaches this
  tab: its cache removes the images of authorized requests of the user who
  signed out (see `net_cache` 0.2.1; not every image that `NetImage.put`
  stored without the mark, see Signing out in the README), and once it has,
  Flutter's `ImageCache` is emptied, and the widgets that show an image of
  that cache stored for an authorized request (after a `NetImage.clearAll`:
  every image of that cache) show it no more and load again after the next
  frame. The same happens when the app calls `clearAuthorized` or `clear` of
  a cache that images load through itself, instead of those of `NetImage` (a
  widget with fixed `headers` with credentials of before does not load
  again: see the item on fixed `headers` above). A load of an image of an
  authorized request through that cache that is in progress then ends as at
  a sign-out: its image is shown to nobody, and is not kept among the parsed
  images (of `net_svg`, for example). Before, the other tab went on showing
  those images, and its `ImageCache` kept them, until it signed out itself
  or was loaded again; and such a load that ended after a `clearAuthorized`
  or `clear` of its cache kept its parsed image, which the next user got
  without a request.
- A load of a parsed image that was in progress when a
  `NetImage.clearAuthorized` or `NetImage.clearAll` started or ended, or
  when a `clearAuthorized` or `clear` of its cache that the app calls
  itself ended, no longer keeps its image among the parsed images, also
  without credentials, and an `ImageCache` that is switched off
  (`maximumSize` 0) no longer keeps the load for a provider that comes
  later: only the listeners of that load get the image. Before, such a
  load of what `NetImage.put` stored for the user who signed out kept
  it, and a later load of that URL got it without a request, also one of
  the next user.
- `NetImage.evict` that is not waited for, right before the cache that it
  removes from closes (the setter of `NetImage.defaultCache` closes the one
  that it replaces when the new one has its directory, or the app closes a
  cache itself), removes the image before that cache closes: it asks every
  cache in the turn of the call, and `close` waits for the removal (see
  `net_cache` 0.2.1). Before, such an `evict` failed with a `StateError` and
  removed nothing while the body of a response that was read was not stored
  yet, and it failed so for the memory cache whenever the app closed that
  cache in the same turn (it asked the caches one after the other).
- A `NetImage` or a `NetImageProvider` that may send credentials (it
  has a `headersBuilder`, or `headers` with credentials) no longer joins
  a load of the same image in progress whose `headersBuilder` returned
  none: it loads with its own headers. Before, the screen of the next
  user, made while a widget of the user who signed out loaded again
  without credentials (the app had cleared them), could show the 401 or
  403 of that load until it was loaded again. One made while the
  `headersBuilder` of that load has not returned yet still shares it,
  and may get its error.
- `NetImage.configure` takes `onCacheError`, called with the errors of
  the default caches that fail no load: those that their `NetCache` gives
  its `onError`, and those that the store of the default disk cache gives
  its own (a failed write to the disk, for example). A
  `NetCacheStoreException` whose `incompleteClear` is set tells that
  `NetImage.clearAuthorized` or `NetImage.clearAll` could not remove
  everything: see "Signing out" in the README; a `NetImage.clearAll`
  that throws because a default cache cannot be cleared gives it that
  failure as well, in such an exception (see `net_cache` 0.2.1). Before,
  these errors were only logged. `NetCacheException`,
  `NetCacheStoreException` and `CacheClearScope` are exported too.

## 0.2.0

- This version fixes cases in which an image of a user who had signed out
  (`NetImage.clearAuthorized`) was shown to the next user: see the fixes
  of `NetImage.clearAuthorized` below, and those of `net_cache` 0.2.0.
  They are in 0.1.0 too: move from 0.1.0 to this version.
- Requires `net_cache` 0.2.0, whose types this package exports: see its
  changelog for what changes right after a response (a response ends
  before it is stored; `NetCache.flush` waits for that).
- `FakeNetImage` sends an image in parts of 64 KB at most, as a network
  does, instead of one chunk: a listener of the provider gets a chunk
  event for each part of an image given with `image` (a `loadingBuilder`
  is built once per frame, with the progress of that frame). A test whose
  own fake client sends
  an image of 512 KB or more in one chunk calls
  `runCacheWorkWithoutTimers` in `setUp` and `runCacheWorkWithTimers` in
  `tearDown` (new in `package:net_image/testing.dart`), or adds
  `await tester.pump(Duration.zero);` once the image is loaded (see
  Testing in the README).
- A widget test that awaits `NetImage.clearAuthorized()` can now need a
  pump before the call ends, when an image of a request with credentials
  was loaded or is stored, and a few dozen or more other images are
  stored: the call then goes through the stored entries once more, in
  slices on timers. The test
  starts the call, pumps (`await tester.pump(Duration.zero);`) and then
  awaits it, or it calls `runCacheWorkWithoutTimers`. With 0.1.0 the
  call ended with no pump (see Testing in the README).
- Code that calls `NetImage.evict` and does not wait for it before it
  sets another `NetImage.defaultCache`: wait for the `evict` first
  (`await`). While the body of an image that was read is not stored yet
  (right after an image came from the network and while it is being
  stored), such an `evict` fails with a `StateError` and removes
  nothing; in 0.1.0 it removed then.
- Fixes of `NetImage.clearAuthorized`: after a sign-out, an image of the
  previous user that was loaded with credentials could be shown to the
  next user for the same URL. In 0.1.0 too. The cases:
  - An image whose response was not stored (`Cache-Control: no-store`,
    for example) stayed in Flutter's `ImageCache`. An image now counts as
    authorized by the headers of its request (`headers`, or what
    `headersBuilder` returned), whether its response is stored or not.
  - An image that was still loading when the user signed out entered the
    `ImageCache` afterwards, and was shown. A load that started before
    the sign-out now gives its image to nobody: a `NetImage` loads
    again, and a listener of a `NetImageProvider` used directly (an
    `Image`, `precacheImage`, a `DecorationImage`) gets an empty image
    (transparent, 1 × 1 pixel) in its place, once, with no error;
    `NetImage.precache` returns false. To show the image of the next user
    there, make the widget anew (a `key` that changes with the user) or
    give each user's images a `cacheKey` of their own.
  - A thumbnail (`thumbnailUrl`) of the previous user stayed shown while
    the image of the next user loaded, or when it failed.
  - An image that `NetImage.put` stored under a URL that was loaded with
    credentials stayed stored. It is removed now when, since the
    previous sign-out (or since the app started), a widget or a provider
    loaded that URL with `headers` that hold credentials, sent
    credentials that its `headersBuilder` returned, or was answered with
    the response of a request with credentials, and the image is still
    shown or in memory. An app removes what it stored with `put` for a
    user itself when that user signs out: see Signing out in the README.
  - A decoded image could stay in the `ImageCache` when its key was
    forgotten while many images loaded (a long list that is flung).
  - A widget that was made while `clearAuthorized` cleared the caches
    could get a decoded image of the previous user.
- `NetImage.clearAuthorized` and `NetImage.clearAll` empty Flutter's
  `ImageCache`: every decoded image that it keeps, of other providers too
  (assets, for example), is decoded again when it is needed next; the
  images that widgets show stay on screen. Before, only the images that
  this package knew by their keys were evicted, so a decoded image of the
  previous user stayed there under another key (a `NetImageProvider`
  inside a `ResizeImage`), and was given to the next listener. In 0.1.0
  too.
- A sign-out lasts from the call of `NetImage.clearAuthorized` (or
  `clearAll`) to its end: an image of an authorized request that started
  to load while the caches were cleared was left in the `ImageCache`, or
  stored again by a cache that had already removed its responses of
  authorized requests, and shown to the next user. In 0.1.0 too. Such a
  load now counts as one from before the sign-out, and sends nothing: an
  image with a `headersBuilder`, or with `headers` of an authorized
  request, that starts to load during the call does not call its
  `headersBuilder` and asks neither the network nor its cache. A
  `NetImage` of such an image that is made meanwhile stays on its
  placeholder until the call has ended, and loads then (also one whose
  `headersBuilder` returns no credentials). Images without headers load
  as usual. `NetImage.prefetch` with `headers` of an authorized request
  follows the same rule: called during a sign-out, it sends nothing and
  returns false when the sign-out has ended.
- A `NetImage` whose nearest route is leaving when the user signs out
  (replaced or popped, on screen only while the transition runs) does not
  load again. Before, such a widget with fixed `headers` of the previous user
  fetched that user's image once more, which was stored and shown to the
  next user. Use `headersBuilder` for credentials that change with the
  user (see Signing out in the README for what fixed `headers` do).
- `NetImage.clearAll` does all that `NetImage.clearAuthorized` does: an
  image of an authorized request that was loading at the call is given to
  nobody, and the widgets that show or load such an image load again
  after the first frame that follows the end of the call (the widgets
  that show other images load again at once, as before, unless they have
  a `headersBuilder`: those load again after the call too). Before, an app
  that called `clearAll` when the user signed out, and then changed its
  screen, got the images of the previous user again, stored and shown.
  In 0.1.0 too.
- `NetImage.clearAll` with a cache that cannot be cleared (its store
  fails) still clears the other caches and removes the images of
  authorized requests from every cache, the one that failed included,
  and then throws that failure (a second one is logged; when the widgets
  could not be told first, for example in the case that the dartdoc of
  `NetImage.clearAuthorized` describes, that failure is thrown and this
  one is logged). Before, it stopped at the first cache that failed: the
  images of the user who signed out stayed in that cache and in those
  after it, and were shown to the next user. In 0.1.0 too.
- `NetImage.clearAuthorized` and `NetImage.clearAll` can be called where
  no binding of Flutter exists (in a test without one, for example): in
  0.1.0 `clearAll` threw there after it had cleared the caches, and so
  did `clearAuthorized` once a provider had made a key for an image that
  it removed.
- An error that the store of the default disk cache reports while it
  goes on using the disk (a flush that failed, files that a clear could
  not delete) is logged as "The image disk cache reported an error."
  Before, each of them was logged as "The image disk cache is not
  available; using memory.", which is now the text of the one case in
  which the store does work in memory from then on. In 0.1.0 too.
- `NetImage.clearAuthorized()` and `NetImage.clearAll()`, called without
  `cache`, also remove the responses of authorized requests from the
  other caches that images were loaded through since the app started
  (`NetImage(url, cache: ...)`). Before, those responses stayed, and
  answered the next user's request for the same URL. In 0.1.0 too. A
  cache that is shared with other requests of the app (an API client,
  for example) loses its responses of authorized requests as well. A
  cache that no image was loaded through yet in this run is not known:
  pass it (`NetImage.clearAuthorized(cache: ...)`; see Signing out in
  the README). The cache's own `clear` and `clearAuthorized` do not tell
  `NetImage`: clear a cache that images are shown from through
  `NetImage`.
- `NetImage.clearAuthorized` reloads the `NetImage` widgets later: they
  show their placeholder from the call on, and load again after the first
  frame that follows its end, with the headers they have by then. Before,
  they loaded again at once: an app that cleared its credentials after
  `await NetImage.clearAuthorized()` got the images of the previous user
  again, stored and shown. The README did not say in which order to do
  the two; it does now (Signing out: the credentials first), with what
  `headers` and `headersBuilder` do at a sign-out.
- A `NetImageFormat` must not change the bytes it is given: `canDecode`
  its `head`, `parse` its `bytes`. They may be the bytes that the cache
  stores.
- A shorter package description, within the length that pub.dev
  recommends.

## 0.1.0

- First release: `NetImage` and `NetImageProvider` cache images on disk and
  in memory with `net_cache`, decode them at the displayed size, show
  loaded images without flicker and report errors without exceptions.
- Thumbnails, keeping the old image while a new URL loads, automatic
  updates, prefetching and signed URLs.
- `NetImage.configure` for the client, cache sizes, retries and logging,
  and `NetImageDefaults` for display settings.
- `NetImage.clearAuthorized()` for signing out.
- `NetImage.configure(formats: [...])` and `NetImageFormat` add image
  formats, such as SVG with `net_svg`. An SVG response without it fails
  with a `NetImageDecodeException` that says how to add it.
- `formatOptions` on `NetImage` and `NetImageProvider` (subclasses of
  `NetImageFormatOptions`) for settings of one image, part of its key.
- `blurHash` on `NetImage` shows a BlurHash as the placeholder, decoded in
  the first frame; `BlurHash.encode` makes one from an image.
- An AVIF or HEIC body that the platform cannot decode fails with a
  message that says so, and is not downloaded again.
- `NetImage.configure(webPersistentCache: true)` keeps images in
  IndexedDB on the web (50 MB), so that they survive reloads.
- The `ImageCache` key includes the device pixel ratio.
- `package:net_image/testing.dart` replaces the network and the caches in
  widget tests.
