# net_cache

An HTTP cache for `package:http` clients. It stores GET responses in memory
or on disk and follows the HTTP caching standard for a private cache (a
cache used by a single client) or, for server-side Dart, a shared cache, so
a response is reused while the server allows it, revalidated cheaply when
it becomes stale, and still available when the device is offline.

- Follows RFC 9111 (private cache, or shared cache with `shared: true`),
  RFC 5861 (`stale-while-revalidate`, `stale-if-error`), RFC 8246
  (`immutable`) and the range requests of RFC 9110.
- Memory store on every platform, including the web; disk store (files
  only, no database) on Android, iOS, macOS, Windows and Linux; IndexedDB
  store on the web (`package:net_cache/web.dart`).
- Offline fallback to stale responses, with the reason in the result.
- Request coalescing, connection limits, timeouts, cancellation and
  optional retries.
- Freshness metadata on every response (`CacheInfo`), forced revalidation,
  update notifications and statistics, for state-management layers.
- Files with extensions and download progress, for video players and PDF
  viewers.
- A local proxy for video and audio players that do their own networking,
  with ranges and HLS playlists (`package:net_cache/proxy.dart`).
- Works with any `http.Client`: `IOClient`, `BrowserClient`, the native
  clients of [`net_http`](https://pub.dev/packages/net_http), or your own wrapper.

**Requirements:** Flutter 3.50 or later, or a Dart program (Dart 3.14 or
later). No native code. A macOS app needs the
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
  - [Signing out](#signing-out)
    - [Other tabs](#other-tabs)
    - [Credentials that the cache cannot see](#credentials-that-the-cache-cannot-see)
    - [Credentials in another header](#credentials-in-another-header)
    - [What an earlier version of the app stored](#what-an-earlier-version-of-the-app-stored)
    - [When a sign-out is not done](#when-a-sign-out-is-not-done)
    - [When a session ends without a sign-out](#when-a-session-ends-without-a-sign-out)
    - [More about the call](#more-about-the-call)
- [Freshness and retention](#freshness-and-retention)
- [Defaults](#defaults)
- [Cache metadata](#cache-metadata)
- [Policies](#policies)
- [Read-only POST](#read-only-post)
- [Headers, signed URLs and cloud storage](#headers-signed-urls-and-cloud-storage)
- [Managing the cache](#managing-the-cache)
- [Files](#files)
- [Video and audio players](#video-and-audio-players)
- [Network behavior](#network-behavior)
- [Logging](#logging)
- [Standards](#standards)
  - [Shared cache](#shared-cache)
- [On the web](#on-the-web)
- [Disk store](#disk-store)
  - [A sign-out while the store works in memory](#a-sign-out-while-the-store-works-in-memory)
  - [Encryption](#encryption)
- [Performance](#performance)
  - [Pauses of the event loop](#pauses-of-the-event-loop)
- [Native HTTP clients](#native-http-clients)
- [Other HTTP clients](#other-http-clients)
- [Testing](#testing)
- [Custom stores](#custom-stores)
- [Maintenance](#maintenance)
- [License](#license)

## Getting started

```sh
dart pub add net_cache # flutter pub add net_cache in a Flutter app
```

```dart
import 'package:net_cache/net_cache.dart';

Future<void> main() async {
  final cache = NetCache();
  final response = await cache.get(Uri.parse('https://example.com/data.json'));
  print(response.body);
  print(response.cacheInfo.source); // network, then cache, revalidated, ...
}
```

`NetCache()` keeps responses in memory. To keep them on disk, pass a
`DiskStore` from `package:net_cache/io.dart` (import it, and `dart:io` for
`Directory`):

```dart
final cache = NetCache(
  store: DiskStore(
    Directory('/path/to/cache/net_cache'),
    maxBytes: 100 * 1024 * 1024,
  ),
);
```

Give the store a directory of its own. In a Flutter app, use one below
the directory that `getApplicationCacheDirectory()` of `path_provider`
returns (add `path_provider` to the app), such as `<cache>/net_cache`.
The store deletes from the folders that it uses there the files that are
not its own, and refuses a directory that it has not used yet when those
folders hold what is not its own: see [Disk store](#disk-store).
`cache.open()`, called at the start of the app without waiting for it,
opens the store before the first request (a `DiskStore` reads its index
then), so that the first request waits less for it.

A memory layer in front of the store keeps small bodies (up to 1/8 of
`memoryMaxBytes`, 32 MB by default) in memory too, so they are served
without reading the disk. `memoryMaxBytes: 0` turns it off. A response
served from it is the list that the layer holds: a reader of a response
stream (`send`) must not change its chunks in place (the bytes that
`get`, `getBytes` and `post` return are the caller's own).

To use the cache where an `http.Client` is expected, use `cache.client` or
a `CachingClient` (with `http` added to the app, and
`package:http/http.dart` imported as `http`):

```dart
final client = CachingClient(inner: http.Client(), cache: NetCache());
final response = await client.get(Uri.parse('https://example.com/a'));
print(response.cacheInfo.freshUntil);
```

`close()` on a `CachingClient` does not close the `inner` client it was
given, nor a cache it was given. After `cache.client` is closed, the next
`cache.client` gives a new client.

`NetCache.instance` is a default cache created on first use, for apps that
need only one.

### Signing out

Who adds the credentials decides what a sign-out takes:

| The credentials are added by | At a sign-out |
| --- | --- |
| the app, to each request (`headers`, `headersBuilder`), on a device also as a `Cookie` header | `clearAuthorized`, as below. For another header than `Authorization` and `Cookie`, also pass [an `isAuthorized`](#credentials-in-another-header): without it, the call leaves their responses |
| the HTTP client, or the browser (cookies on the web) | nothing for the cache, when [what differs by user stays out of the cache](#credentials-that-the-cache-cannot-see) |

An app that calls `clearAuthorized` also:

- lets no user sign in while the call fails, and makes it again when it starts
  and no user is signed in, or when a sign-out had begun and was not done.
- notes whose responses the cache holds, for a session that ends
  [without a sign-out](#when-a-session-ends-without-a-sign-out).
- lets the requests that write (a `PUT`, a `POST`) end before a sign-out, and
  checks, before it shows or saves what a request returned (a profile, a renewed
  token), that the user who made it is still the one signed in: a request that
  was sent before a sign-out can still end after it.
- asks for no URL that answers for the current user while none is signed in.
- uses an HTTP client that keeps no cookies, when it passes a `Cookie` header:
  one that keeps them would add those of the user before.
- on the web, has the [other tabs](#other-tabs) load their page again at each
  sign-out and sign-in, and the server send, with the responses that differ by
  user, a `Vary` that names the header with the credentials
  (`Vary: Authorization`, for example), or `Cache-Control: no-store`: the
  browser has [a cache of its own](#on-the-web).

Responses to authorized requests (by default, requests with an
`Authorization` or `Cookie` header) are stored too, and marked. When the
user signs out or switches accounts, call:

```dart
// 1. Before the call: remove the credentials of that user.
await cache.clearAuthorized();
// 2. After it has returned: save the credentials of the next user, and start
//    their requests.
```

Otherwise a URL that answers for the current user (such as a profile API)
can return the previous user's stored response, unless the server sends
`Vary: Authorization`.

The app can end during a sign-out, also before the call has written anything.
So make the same call when the app starts and no user is signed in, or the call
before was not done. And let no user sign in while the call fails:

```dart
/// Whether the last call left something, or did not end: see "When a sign-out
/// is not done". A file that could not be deleted can still be there after a
/// restart.
var incomplete = false; // Here: what `note` wrote before.

Future<void> note(bool value) async {
  incomplete = value;
  try {
    // Here: write it where it outlasts the app (in its settings, for example),
    // and wait until it is written.
  } catch (_) {
    // Go on: the call still removes what is stored.
  }
}

/// Whether the call in progress failed.
var failed = false;

void onError(Object error, StackTrace stackTrace) {
  if (error is NetCacheStoreException && error.incompleteClear != null) {
    failed = true;
    note(true);
  }
}

final cache = NetCache(
  store: DiskStore(
    Directory('/path/to/cache/net_cache'),
    maxBytes: 100 * 1024 * 1024,
    onError: onError,
  ),
  onError: onError,
);

Future<bool> takeSteps() async {
  final again = incomplete;
  failed = false;
  await note(true); // The app can end at any moment from here on.
  try {
    // Here: remove the credentials of the user.
  } catch (_) {
    failed = true; // The call still removes what is stored.
  }
  try {
    // After a sign-out that failed, `clear`: it tells of the files that are
    // left each time, and not only the first time.
    await (again ? cache.clear() : cache.clearAuthorized());
  } catch (_) {
    failed = true;
  }
  if (!failed) await note(false);
  return !failed;
}

/// The sign-out in progress: a second call meanwhile gets the same one.
Future<bool>? running;

/// Returns whether the next user can sign in.
Future<bool> signOut() =>
    running ??= takeSteps().whenComplete(() => running = null);

/// Call it when the user signs out, and when the app starts and no user is
/// signed in, or [incomplete] is true.
Future<void> beforeSignIn() async {
  if (await signOut()) {
    // Show the sign-in.
  } else {
    // No sign-in: show an error, with a button that calls this again.
  }
}
```

(The index file of a `DiskStore` can keep the URLs of the removed responses
for a long time: see [More about the call](#more-about-the-call). `clear`
removes them.)

Remove the credentials before the call. From the call on, make
no request with them, and no URL of `NetCacheProxy.urlFor` with
them: for the cache, such a request is one of the next user, and its
response is stored. Start the requests of the next user when the call has
returned. One that starts during the call still gets nothing that the
previous user stored: it waits for the call to remove that before it
reads the store, for `responseTimeout` + `idleTimeout` at most. After
that time, it reads nothing of the store and goes to the network, and its
response is stored as usual. `peek`, `contains`, `entries` and
`storedHeaders` (of an entry that holds only some of the headers) wait in
the same way, and find nothing after that time.

With `net_image`, wait for `NetImage.clearAuthorized()` or
`NetImage.clearAll()` in the same way. Without a `cache`, they sign out of the
caches that show images; make the call with each other one as well:

<!-- no-check -->
```dart
// 1. Before the call: remove the credentials of that user.
await NetImage.clearAuthorized();
await cache.clearAuthorized(); // The one of the other requests.
// 2. After it has returned: save the credentials of the next user, and start
//    their requests.
final profile = await cache.get(profileUrl, headers: headersOfNextUser);
```

Such a call signs out of the caches in steps, and each step ends the
authorized requests that wait by then (see below), also one that the app made
since the call. When such a request ends with a `NetCacheCancelledException`,
make it again. (A public one can end so too, when an image is first loaded
through its cache while the call runs.)

A `removeWhere` with `forSignOut` alone is no sign-out: call
`clearAuthorized` first (with `net_image`, `NetImage.clearAuthorized` does
both).

If several `NetCache` objects share a store, make the call with each of
them, and start the requests of the next user when all of these calls have
returned. (On the web, an authorized one can still end in the 2 seconds after
that: see [On the web](#on-the-web).) What is said above of a request that
starts during the call holds only for a store that one `NetCache` uses.

On the web, the browser keeps an HTTP cache of its own, which the call does not
empty, and the tabs of a site share the database of an `IndexedDbStore`: the
call removes what every tab stored there, and the other open tabs sign out too,
once they learn of it. When more than one tab can be open, give each user a
database of their own (a `name` with the SHA-256 of the user's id): so the next
user gets nothing that a tab still wrote while it closed. Note each `name`
before you open it (in `localStorage`, for example), and keep the note. When the
page loads, and when a user signs in, call `clear` on the databases of the users
who are not signed in, in this tab or in another one, and on the one that all
users shared before. (In a tab that still uses the database, a `clear` ends the
requests that wait, and images that still load end with an error.) See
[On the web](#on-the-web) for both.

#### Other tabs

Each tab has a cache of its own. With another store than an `IndexedDbStore`,
such as the default `MemoryStore`, it learns nothing of a sign-out in another
tab. So at each sign-out, before the next user signs in, and after each request
that signs in, also when it failed or got no answer, tell the other tabs (with a
`BroadcastChannel`, for example). Have each one clear its cache, close it, and
load the page again, also when one of the first two fails or does not end within
a time limit. (Without the `clear`, a tab that was stopped can have stored a
response since, and without the `close`, a request that waits can still go out
while the page ends.) An upload in another tab ends then, too: let it end first.
When a page loads, have it listen for these messages first, and then ask who is
signed in.

The browser can stop a tab in the background, and the message reaches it late.
So when a tab comes to the front again, or its window gets the focus (at
`visibilitychange`, `pageshow` and `focus`), check whether the user who is
signed in now is the one that the page shows (ask the server, not the cache,
with `no-store` on its answer), and do the same when not. When no answer comes,
ask again later. The browser can also show a page again as it was, when the user
goes back to it from another one, such as a page of the server on which another
user has signed in: `pageshow` tells so (`persisted`). Hide the page then, and
load it again at once, without the check.

#### What the call does

- Authorized requests still in progress do not store their responses after it.
  And no request still in progress, authorized or not, returns anything of the
  store after it, or is sent any more: one that waited for the store, for its
  `headersBuilder`, for a connection, for a retry, for the body of another
  request for the same response, or for the server to confirm its stored
  response fails with `NetCacheCancelledException`. What the server itself
  answers to a request that was sent before the call still arrives (but for an
  error such as a 503 when there is a stored response, and for a `getFile`
  whose body has arrived and is not stored yet: both can end with that
  exception too). So does the rest of a body that is being read, also a stored
  one that a `get` found before the call and waits for, but for a large one
  that the app stopped reading for 2 seconds or more (a public file or a paused
  video too): the cache can have given up its connection (see **Flow control**
  in [Network behavior](#network-behavior)), does not ask for the rest any
  more, and the body ends with the same exception once it is read on. (A
  request that writes at the server, such as a `PUT` or a `POST` without
  `CachePost`, is sent all the same: let it end before the call.) Catch this
  exception where a request can be in progress at a sign-out: it is no failure
  of the network, and the same request can be made again at once, with the
  credentials of the user who is signed in by then. A request made after the
  call does not fail so (but see above for `net_image`).
- When the store cannot remove some of these responses (a store of your
  own whose `remove` throws, or an `IndexedDbStore` whose database
  refuses), or cannot list them, the call does not throw. Those
  responses are not returned while the app runs (on the web: in this
  tab); their removal is tried again at the next `flush`,
  `clearAuthorized`, `clear` and `close`; and `onError` gets one
  `NetCacheStoreException` whose `incompleteClear` is set, with their
  number, at the call and at each `flush` at which some are still there.
  The count that the call returns leaves them out, and so do `entries()`,
  `storedHeaders`, `removeWhere` and `remove` (`count()` and
  `totalBytes()` do not). A
  response that the cache stores for the same request (for the next
  user), or a `put` for its key, takes the place of one of them. When
  they cannot be listed, no stored response of an authorized request is
  returned until a removal of all of them worked; when more than 1,000
  cannot be removed at once, until a `clear` worked (meanwhile, the cache
  removes the stored responses of authorized requests at each `flush`).
  If they are still there when the cache closes, or `close` did not wait
  longer than its 5 seconds for their removal, or more than 1,000 could
  not be removed at once and no `clear` worked since, `onError` gets one
  more such error, which says so: the store may return them when it is
  opened next, so call `clearAuthorized` then, before anything reads the
  cache.
- A `DiskStore` deletes the parts of interrupted downloads that an
  earlier version kept in its directory when it opens, and uses none of
  them (see [Network behavior](#network-behavior)). It tries again to
  delete the files that it could not delete then at each
  `clearAuthorized` and `clear`. While some are left, the call does not
  throw either: `onError` gets one `NetCacheStoreException` whose
  `incompleteClear` is set, and the store tries again at the next of
  these calls, when it closes and when it opens next.
- When a `DiskStore` cannot delete the body files of the responses that
  the call removed, the call does not throw either: `onError` gets one
  `NetCacheStoreException` whose `incompleteClear` is set, with their
  number (after a `clear`, the `onError` of the store gets it). When the
  call left something else too (a response, or files as above),
  `onError` gets the report of that alone, and the next start deletes
  those files with the rest (see `pending-clear` below). No entry
  names those files, so none of them is returned; the store tries again
  to delete them when the app calls `flush` and when it closes, and up to
  16 of them at each flush that it starts by itself, and deletes them
  when it opens next.
- It returns once the store wrote the removal (a `DiskStore` its index,
  with the files deleted; those that an earlier run left without an entry,
  when it ended, go shortly after the store opened, and are not returned), so
  that an app that ends or is killed right afterwards does not find those
  responses when it starts again. When the store cannot write its index
  then, the call returns all the same:
  the store tries again by itself, and `flush`, another
  `clearAuthorized` and `close` try at once. `onError` gets the failure,
  also when any other flush met it first: a `DiskStore` then writes its
  index anew before the call returns, and the failure of that write is
  the one told. While the file `pending-clear` (below) is there, the
  next start removes those responses again.
- A `DiskStore` writes a file named `pending-clear` in its directory
  before the removal, with its scope (the responses of authorized
  requests; all of them for a `clear`), and deletes it once the removal
  is written and synced, and none of the files of an earlier version
  above is left.
  When the app ends or is killed before that, the next start finds the
  file and removes that scope again before the store returns anything
  (what the next user stored before the app ended included), and deletes
  the file once that removal is written. This has three limits:
  - When the store cannot write that file, `onError` gets a
    `NetCacheStoreException` whose `incompleteClear` is set, and the call
    removes all the same. If the app then ends before the removal is
    written, the next start still finds those responses: `entries()` can
    list them, with their URLs, until each is first read; none of them
    is returned, unless their files could not be deleted either
    (`onError` got that failure too): then the next start can return
    them.
  - A store that works in memory since it opened, or that could not open
    its directory, deletes there what earlier runs stored only when it
    can take the directory during the call, or when it closes: see
    [A sign-out while the store works in memory](#a-sign-out-while-the-store-works-in-memory).
  - A `DiskStore` syncs its index file to the device before the call
    returns, so that the removal stays after a power loss or a crash of
    the operating system right after it, with two exceptions.
    On macOS and iOS, Dart syncs with `fsync`, without `F_FULLFSYNC`
    (see [fsync(2)](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/fsync.2.html)):
    the device may still hold the bytes in its cache, and a power loss
    can lose them.
    And the directory is not synced (Dart cannot open a directory to
    sync it): when the index file was written anew shortly before the
    power loss (by a `clear`, a compaction, the call itself after a write
    of the index that failed, or the store when it opened or made its
    directory again), whether its new name stays depends on the file
    system, and the index from before can come back, with those
    responses. The file `pending-clear` may be gone too, when it was
    written shortly before the power loss: the next start then does not
    remove the scope again.

#### Credentials that the cache cannot see

A cookie jar of the HTTP client, or the browser, can change the credentials at
any moment, and the cache cannot see it. So, in such an app:

- **Keep what differs by user out of the cache**: send all requests of a user
  with the HTTP client itself, those that write (`PUT`, `POST`, `PATCH`,
  `DELETE`) too. One that waits in the cache is sent with the credentials of the
  moment at which it goes out. Only what is the same for everyone goes through
  the cache.
- **Get the bytes of the images of a user with that HTTP client, and show them
  with `Image.memory`.** Drop these bytes when the user changes, also those that
  arrive only then. (`Image.network` and `NetImage` keep an image under its URL,
  and `Image.network` does not use that client.)
- **In a browser, load the page again when the user changes**: at each sign-out,
  and after each request that signs in, in the [other tabs](#other-tabs) too.
  Have the server send `Cache-Control: no-store` with what differs by user: the
  browser has [a cache of its own](#on-the-web).

When an earlier version of the app did send them through the cache, see
[What an earlier version of the app stored](#what-an-earlier-version-of-the-app-stored).

An app that keeps the responses of its users adds the credentials to each
request itself, on a device also as a `Cookie` header, and signs out as above.
(In a browser, do not give up `HttpOnly` cookies for this: no script can read
them.)

#### Credentials in another header

The cache sees only the headers it is given. Add credentials with
`headers`, `headersBuilder` or a wrapper around the cache, not inside the
injected `http.Client`: headers added there are invisible to the cache
(but for those that the `request` of its response shows, such as those
that a `RetryClient` added before it sent the request again), so the
response is neither marked nor matched by `Vary`. For credentials in
another header than `Authorization` and `Cookie`, pass your own test:

```dart
final cache = NetCache(
  isAuthorized: (headers) =>
      hasCredentialHeaders(headers) ||
      headers.keys.any((name) => name.toLowerCase() == 'x-api-key'),
);
```

Let it answer from the headers it is given, and not from the state of the app
(`user != null`, for example), which can change while a request is in progress.
Compare the names of the headers with `containsKey`, which finds a name in any
case, or with `toLowerCase()`, as above: a test that compares them in another
way is asked with the names as the app gave them, in lower case (`x-api-key`)
and with capitals (`X-Api-Key`), and with no other spelling (`X-API-Key`, for
example). When the HTTP client or the browser adds the credentials, the headers
do not show them: see
[Credentials that the cache cannot see](#credentials-that-the-cache-cannot-see).
A request for which the test told true once stays an authorized one, and one for
which it throws counts as one too (a warning in the log tells so).

`NetImage` has two caches of its own, which do not get this test: when images
take such a header, set both `NetImage.defaultCache` and `NetImage.memoryCache`
to a `NetCache` with the same `isAuthorized` before the first image loads, and
give them no directory (or `name`) that they used before, for the reason that
follows.

#### What an earlier version of the app stored

Give the cache another directory (an `IndexedDbStore` another `name`), and
remove the old one each time the app starts or a page loads (delete the
directory, or call `clear` on a `NetCache` with a store of the old `name`), when
an earlier version of the app:

- sent what differs by user through the cache although the HTTP client or the
  browser adds the credentials.
- stored responses before its `isAuthorized` counted the header with the
  credentials (it passed none, or one that did not count that name): they have
  no mark, and a sign-out leaves them.

#### When a sign-out is not done

Give a `DiskStore` an `onError` of its own as well: the failure of a
flush that the store starts by itself goes to that one, and not to the
`onError` of the cache. Treat an error whose `incompleteClear` is set as
a sign-out that is not done, when either of the two gets it during the
call or afterwards: sign out again (once the call has returned, not from
`onError`), and let no user sign in before a sign-out ends without such an
error. (`clear` also throws when the clear of the store fails.) When it fails
each time, because the directory cannot be used, for example, give the cache
another directory, and keep to that one. The one before can still hold what
earlier users stored: do not use it again, and delete it when that is possible.
A `DiskStore` that could not open its directory does not try again, and each
sign-out fails: `await store.isDiskAvailable()` returns false then (a method of
the `DiskStore`, not of the cache). Once the directory can be used, close that
cache, make it again with a new `DiskStore` on the same directory, and sign out
with the new one. See also
[A sign-out while the store works in memory](#a-sign-out-while-the-store-works-in-memory).
An `IndexedDbStore` and a store of your own keep no mark like the file
`pending-clear` (above): when the page loads again or the app starts
again before such a call worked, they can return what the call left. So
with them, also note such an error where it outlasts a reload or a
restart (the app's own settings, for example), and at the next start
call `clearAuthorized` (`clear` when its `incompleteClear` is
`CacheClearScope.all`) before the first request, until a call ends
without that error.

A file that `getFile` returned from a cache without a `DiskStore`, or that is
temporary, is known to that cache alone: when it cannot be deleted at a
sign-out, sign out again with the same cache. When the app ends before one, the
files of a cache without a `DiskStore` stay: give a cache whose files hold what
belongs to a user a `DiskStore`, or keep the paths of these files, and delete
them.

A `DiskStore` whose directory another store holds, as when the app runs twice
at the same time, cannot sign out either: give each its own directory. And do
not close the cache before a sign-out: `clearAuthorized` and `clear` of a closed
one throw a `StateError`, and `NetImage.clearAuthorized` only logs that.

#### When a session ends without a sign-out

A session can expire, or end at the server, and then another user can sign in.
When the app learns of the end, call `beforeSignIn`, as at a sign-out. It does
not learn of it when it was closed meanwhile. So note whose responses the cache
holds, where the note outlasts the app (its settings, for example): write it
before the first request of a user, and delete it when a sign-out is done. When
the app starts, and when a user signs in, and the note names another user or
none, call `clearAuthorized` before their first request.

#### More about the call

With `net_image`, call `NetImage.clearAuthorized(cache: cache)` instead,
for a cache that it shows images from: that call also removes the images
that `NetImage.put` stored under the URLs that were loaded with
credentials, and drops the decoded images at the call (after a call on
the cache itself, `net_image` drops them once the cache has removed).
An app that stays on the same screen after a sign-out waits for that call, and
then gives the screen another `key`, so that every image on it loads again:

<!-- no-check -->
```dart
// The images are below a KeyedSubtree(key: _images, child: ...).
await NetImage.clearAuthorized(); // or NetImage.clearAll()
if (!mounted) return;
setState(() => _images = UniqueKey());
```

Without the new key, an image that waited at the call, also a public one, can
show its error, also some time after the call: when it waited for a connection
or a retry, once its turn comes. `NetImage.retryAll()` loads the ones again that
show their error by then.

The details:

- A body of such a request that is being downloaded, or that was read and
  is not stored yet, is no longer written from the call on. What was
  written of it (a temporary file of a `DiskStore`) is deleted before the
  call returns (or, when the cache is closed meanwhile, before `close`
  returns, which waits 5 seconds at most). When the store cannot delete
  that file, it can stay until the store is opened next, and nothing is
  told: the cache never returns what such a file holds. When a store does
  not end the write of a body within `responseTimeout` + `idleTimeout`,
  the call goes on without it, and the temporary file is deleted when that
  write ends, or when the store is opened next. Its readers still get the
  rest of the body, except a reader that had fallen behind the others and
  would have read the rest from the store, which fails.
- A file that a reader is still reading stays until the reader has read
  it, or let go of it (with a response whose body is never read and that
  the app still holds: until the store is opened next; closing the cache
  does not delete that file). A read whose stream was cancelled closes the
  file a moment later, later on Windows: the call, `flush` and `close`
  wait for that, 1 second at most, so that the file is gone when they
  return. They do not wait for the
  read of an encrypted body that still waits for a file slot (all
  `maxOpenFiles` in use): its file goes once that read has one, or as the
  store closes (on Windows, when the store is opened next).
- The files that `getFile` returned for such requests are deleted, also
  a stored file that it protects, and a `getFile` of such a request that
  is still in progress fails with `NetCacheCancelledException` (see
  [Files](#files)).
- A `NetCacheProxy` of the cache takes a new token: from the call on, it
  refuses the URLs that it made before, also those made without headers
  (see [Video and audio players](#video-and-audio-players)).
- A stored response that an authorized request revalidates counts as
  authorized too.
- `clear` does the same, also when the store cannot be emptied: it then
  throws what the store threw, `onError` gets it as well (once, as a
  `NetCacheStoreException` whose `incompleteClear` is
  `CacheClearScope.all`), and it has removed the responses of
  authorized requests all the same (if a `DiskStore` cannot write to its
  directory at all and the app ends before it can again, the next start
  may still find them: call `clear` again).

A store keeps, with each entry, the SHA-256 hash of each value of the
request headers that its response names in `Vary`, to match later
requests, and never the value: with `Vary: Authorization` or
`Vary: Cookie`, that value is the credential itself. The hash is not
salted, so a value that can be guessed (a short or common one) can be
found from it by trying values. It can be found in the same way from
the id of the entry, which is made from its key and those values, and
which names the files of a `DiskStore` and the records of an
`IndexedDbStore` without a `cipher`. A `DiskStore` keeps the record of
a removed entry (by `clearAuthorized` too) in its index file until it
writes the file anew: its key and URL (with the query), its status,
times, size and body digest, the headers kept in the index (such as
`ETag`, `Last-Modified` and `Content-Type`), the hashes, the id and a
few other fields (such as its file extension and whether its request
was authorized). It
writes the file anew at a `clear`, when it compacts it (once the file
holds more than twice the records it needs plus 1,000) and after some
failures: a cache that changes little can keep such a record for a long
time. Its response is deleted, and is not returned. Give the store a
`cipher` (see [Encryption](#encryption)) when its files must not show
these either.

Before 0.2.1 the values themselves were kept. A `DiskStore` or an
`IndexedDbStore` of an earlier version is written anew with the hashes
when 0.2.1 opens it. When it cannot be written (a full disk, for
example), the values stay in it until it can be: a `DiskStore` tries
again at each flush, an `IndexedDbStore` at the next page load. A
`clearAuthorized` or `clear` that finds such a `DiskStore` index file
still there tries once more to write it anew, and deletes it when it
cannot: a start of the app before the store writes its index then finds
none, and starts empty (the lock and owner files stay). When it cannot
delete the file either, `onError` gets a `NetCacheStoreException` whose
`incompleteClear` is set, and the store tries to delete it again when it
closes. A tab of an earlier version that stays open
(not loaded again since 0.2.1 came) still writes the values into an
`IndexedDbStore` database of 0.2.1: a store writes such a record anew
with the hashes when it opens the database, and when it reads its index
again before a sign-out; when it cannot, `onError` gets a
`NetCacheStoreException`, and the store tries again then. A store of
your own keeps what an earlier version gave it until each entry is
replaced or removed, and such an entry no longer matches a request.

`storeAuthorizedResponses` chooses where these responses go:
`AuthorizedStorage.store` (the default; on disk with a `DiskStore`),
`AuthorizedStorage.memoryOnly` (never written to the device; for API data
that must not stay on it) or `AuthorizedStorage.none`. What the store holds
already is still returned with `none`: call `clear` once when you change to it.
A stored response that an authorized request revalidates moves to memory with
`memoryOnly`, and stays as it was with `none`. With `memoryOnly`, one too large
for memory stays as it was, unless it was stored for an authorized request (with
`store`): that one is removed, and a GET that revalidated it downloads it
again. A shared cache (see [Shared cache](#shared-cache)) uses neither this
setting nor `clearAuthorized`.

`clearAuthorized` removes what the cache marked, and the cache marks a
response when `isAuthorized` found credentials in the headers of its
request (by default, an `Authorization` or a `Cookie` header). So the
call leaves:

- A response to a request with credentials in the user info of its URL
  (`https://user:password@host/…`): an HTTP client such as the one of
  `dart:io` sends them, but the response is not marked, and the user
  info is part of the key that the store writes. Pass credentials with
  `headers` instead.
- A response to a request with a token in the query of its URL (a signed
  URL): `isAuthorized` is given the headers only. A later request for
  the same URL, or with the same `cacheKey`, gets it.
- A response to a request whose credentials the HTTP client added by
  itself. A browser adds its cookies to the requests to the origin of
  the page, and to those to other origins when the `withCredentials` of
  the `BrowserClient` is true; a client that keeps cookies of its own
  can add them as well. The cache cannot see them, and takes the requests
  of two users for the same: see
  [Credentials that the cache cannot see](#credentials-that-the-cache-cannot-see).
- What `put` and `putStream` stored without `authorized: true`, unless
  it replaced a response that was marked: it keeps that mark.
- A response to a request without credentials that is stored with its
  `Set-Cookie` header (`storeSetCookie: true`).

When such responses differ by user, keep those whose credentials the HTTP client
adds out of the cache. For the others, send a header that `isAuthorized` counts
as well, give each user's responses a `cacheKey` of their own (and sign out as
shown above all the same: it ends the requests that wait), or remove them when
the user signs out (`remove` and then `flush`, which writes the removal, or
`clear`).
What `put` and `putStream` store for one user takes `authorized: true` (or a
`cacheKey` for each user, or that removal): a header does not mark it.

A `cacheKey` for each user has the user in it, before what they share:

```dart
const userId = '42'; // the user who is signed in
final profile = await cache.get(
  Uri.parse('https://example.com/me'),
  cacheKey: 'user-$userId/me',
);

// When the user changes, sign out as shown above all the same.
```

A user added after the URL with a `#` does not separate them: a key that
is a URL is used without its `#` and what comes after it.

`remove` and `removeWhere` do not stop a request of that kind that is still in
progress: its response is stored when it ends, and the same request made
meanwhile shares it. After a `clear`, or a `removeWhere` with `forSignOut`, the
response of one that was sent before is stored as well when it ends, but one
that still waits ends with an exception, and the same request made after the
call shares none with those made before (see above). An `abortTrigger` ends
such a request, but not the one that the cache makes in the background after it
returned a stale response (`stale-while-revalidate`); a sign-out as shown above
covers both. `close` waits for the `remove` and `removeWhere` calls in progress
before it closes the store, also for those called right before it in the same
turn and not waited for, for 5 seconds at most: one that has not ended then
stops, and returns what it removed, with a warning in the log (but for a store
whose removal never ends, under the id of an entry that a response or a `put`
is to replace: see `close`).

## Freshness and retention

These are two different settings:

| | Freshness | Retention |
| --- | --- | --- |
| Means | How long a stored response may be used without asking the server | How long a response stays in the store, and how much space the store uses |
| Set by | The server (`Cache-Control`, `Expires`), with heuristics when it says nothing (`FreshnessOptions`) | The store (`maxBytes`, `maxEntries`, `maxUnusedAge`) |
| When it ends | The response is revalidated before use (a `304 Not Modified` costs a few hundred bytes) | The response is removed |

A stale response stays in the store until it is evicted, so it can be
revalidated cheaply and shown while offline. When the store is over its
limits, the least recently used entries are removed, starting with expired
entries that cannot be revalidated (no `ETag` or `Last-Modified`), until
the store is at 90% of the limit, so that the next writes do not have to
evict again. A response larger than 90% of `maxBytes` is not stored, since
the store could not get back below that. The 90% is fixed. The store keeps
its entries in the order of use, so eviction only reads the entries it
removes, and works in steps of about half a millisecond. `trim` (also the
automatic one, which first removes the entries not used for
`maxUnusedAge`) lets the responses being stored, `put`, `clear`, the
sign-outs and `close` in between its steps, so they wait for one step,
not for the whole trim. The eviction that a write starts runs within that
write, and the next writes wait for it.

By default the cache follows the server. When the server sends no caching
headers, heuristic freshness applies: 10% of the time since
`Last-Modified`, at most 24 hours, and nothing without `Last-Modified`.
`FreshnessOptions` changes this, and can override the server
(`minimumFreshness`, `ignoreNoCache`); these overrides go beyond the HTTP
standard, so use them only for servers you cannot change. `no-store` is
never overridden.

## Defaults

| Setting | Default |
| --- | --- |
| Store | `MemoryStore` (32 MB) |
| Memory layer in front of a store (`memoryMaxBytes`) | 32 MB |
| Disk store size | Required (`DiskStore(maxBytes: ...)`) |
| Entries unused for this long are removed | 30 days |
| Heuristic freshness with `Last-Modified` | 10%, at most 24 hours |
| Heuristic freshness without `Last-Modified` | None |
| `FreshnessOptions.images` | 10%, at most 7 days; 7 days without `Last-Modified` |
| Stale responses while offline | Yes, without a limit (`maxOfflineStaleness`) |
| Timeouts (response headers, body idle) | 30 s, 30 s |
| Retries | 0 (`RetryOptions`) |
| Longest `Retry-After` wait that is retried | 30 s (`RetryOptions.maxDelay`) |
| Connections (per host, total) | 6, 12 |
| Conditional requests | Yes (on the web: no, see below) |
| Kind of cache | Private (`shared: false`) |
| Responses to authorized requests (`Authorization` or `Cookie`) | Stored and marked (`AuthorizedStorage.store`) |
| `Set-Cookie` | Not stored |
| Responses to POST | Not stored, unless the request has `CachePost` |
| 404 and 410 without explicit freshness | Remembered in memory for 1 minute (`FreshnessOptions.errorCacheDuration`) |
| Disk store that cannot use its directory | The error is thrown when the store opens, for example `NetCacheStoreLockedException` (`DiskStore(fallbackToMemory: false)`); see "Disk store" for a directory deleted while the app runs |
| `getFile`: kept from eviction until `release()` / temporary files removed after | 24 hours / 24 hours |
| Persistent store on the web | None (`IndexedDbStore`, 50 MB, when passed) |
| Store encryption | None (`cipher:` of `DiskStore` and `IndexedDbStore`, see [Encryption](#encryption)) |
| Interrupted downloads | Start from the beginning (`resume` has no effect) |
| Local proxy for players (`NetCacheProxy`): headers for other hosts in HLS playlists / largest playlist rewritten | Not sent (`headersForOtherHosts`) / 4 MB (`maxPlaylistBytes`) |
| Log level | `LogLevel.warning` |

## Cache metadata

Every response has `cacheInfo`:

- `source`: `network`, `revalidated` (the server answered 304 and the
  stored body was returned), `cache` (fresh, no request),
  `staleWhileRevalidate`, `staleIfError` (the server or the network
  failed), `notModifiedPassthrough` (a 304 to your own conditional request)
  or `cacheMiss` (`only-if-cached` or `CachePolicy.cacheOnly` with nothing
  usable stored; `missReason` tells why).
- `freshUntil`, `isStale`, `staleReason`, `requiresRevalidation`,
  `staleWhileRevalidateUntil`, `staleIfErrorUntil`, `age`, `storedAt`,
  `lastAccessedAt`, `etag`, `lastModified`, `cacheKey`,
  `isHeuristicFreshness`, `size`.

`revalidated` means the content is the same as before, so a layer above
can skip parsing the body again or rebuilding its UI.

`cache.peek(url)` and `cache.contains(url)` read the metadata without the
network.

## Policies

```dart
final url = Uri.parse('https://example.com/feed');
// Always ask the server, even when the stored response is fresh.
await cache.get(url, policy: CachePolicy.revalidate);
// Ignore the stored response, and store the new one.
await cache.get(url, policy: CachePolicy.reload);
// Never use the network. Stale responses are returned too, except those
// with no-cache or must-revalidate (504 with source cacheMiss, as when
// nothing is stored).
await cache.get(url, policy: CachePolicy.cacheOnly);
// Neither read nor write the store.
await cache.get(url, policy: CachePolicy.networkOnly);
```

A `Cache-Control` header on the request works as the standard says:
`no-cache` revalidates, `no-store` bypasses the store, and `max-age`,
`max-stale`, `min-fresh` and `only-if-cached` are honored. A request with
its own `If-None-Match` or `If-Modified-Since` is sent as it is, and a 304
is returned to the caller.

## Read-only POST

APIs that read data with POST, such as GraphQL queries and search APIs,
can have their responses stored. Each request opts in with `CachePost`;
there is no setting that stores every POST, so a POST that changes data is
never stored by mistake.

```dart
final response = await cache.post(
  Uri.parse('https://api.example.com/graphql'),
  headers: {'content-type': 'application/json'},
  body: '{"query": "{ products { id name } }"}',
  cachePost: const CachePost(freshFor: Duration(minutes: 5)),
);
```

- The response is stored under the URL, the body (its SHA-256), the
  `Content-Type` and the request headers named in `keyHeaders` (none by
  default). With a `cacheKey`, it is stored under that key whatever the
  body.
- It stays fresh for `freshFor`, or for its `max-age` when that is
  shorter. Only 2xx responses are stored, and never with `no-store` or
  `no-cache`.
- It is not revalidated: once stale, the POST is sent again. Offline and
  after a server error a stale response is returned as for GET, and
  `CachePolicy.cacheOnly` returns it.
- A successful POST, PUT, PATCH or DELETE to the same URL without
  `CachePost` removes the stored POST responses of that URL. With an API
  that reads and writes through one URL (GraphQL), every write clears the
  stored reads.
- A request with a streamed body (`http.StreamedRequest`,
  `http.MultipartRequest`) is sent without being stored
  (`NotStoredReason.streamedBody`).

`send` takes `cachePost` too, for an `http.Request` built by hand.

## Headers, signed URLs and cloud storage

Headers are not part of the cache key; a server that varies a response by
a header says so with `Vary`, and each variant is stored separately.
Without `Vary`, the stored response to a request with credentials is
returned to every request for that URL, also to one without credentials (a
[shared cache](#shared-cache) stores fewer of these responses).
`headersBuilder` creates headers asynchronously (for example an access
token) and is called only when the network is needed, for a `GET` and for a
`POST` with `cachePost`. For any other request, such as a `PUT`, it is not
called: give that one its `headers`.

URLs that change for the same content, such as signed URLs, would never
hit the cache. Give such a response a stable `cacheKey`, and use
`resolveUrl` to get the URL only when the network is needed:

```dart
final response = await cache.get(
  Uri.parse('https://storage.example.com/placeholder'),
  cacheKey: 'avatars/42',
  resolveUrl: () async => Uri.parse('https://storage.example.com/a?sig=1'),
  headersBuilder: () async => {'authorization': 'Bearer token'},
);
```

`resolveUrl` requires a `cacheKey`; without one, the request fails with an
`ArgumentError`.

## Managing the cache

```dart
await cache.put(
  'https://example.com/avatar.png',
  [/* bytes just uploaded */],
  freshFor: const Duration(days: 30),
  headers: {'content-type': 'image/png'},
);
print(await cache.prefetch(Uri.parse('https://example.com/next')));
print(await cache.totalBytes());
print((await cache.entries()).length);
await cache.remove('https://example.com/avatar.png');
await cache.removeWhere((entry) => entry.key.contains('/drafts/'));
await cache.trim(); // Also runs on its own, in small steps.
await cache.flush(); // Waits for bodies being stored, writes metadata.
await cache.clear();
await cache.close();
```

For a button that empties the cache, use `cache.removeWhere((entry) => true)`:
the requests in progress go on (a `getFile` whose body is removed before its
file is ready ends with a `NetCacheStoreException`: call it again). `clear` is
a sign-out as well, and ends some of them (see [Signing out](#signing-out)).

What `put` and `putStream` store is marked as the response of an
authorized request with `authorized: true`, and when it replaces one that
was marked, also one with `Vary` values (to store one without the mark,
`remove` the key first): `clearAuthorized` removes it, and
`storeAuthorizedResponses` applies to it (with `AuthorizedStorage.none`,
and in a shared cache, it is not stored, and the `CacheInfo` returned
says so). Such an entry is not stored when `clearAuthorized` or `clear`
runs while the call is in progress; with `AuthorizedStorage.memoryOnly`
and a store other than a `MemoryStore`, nor is one that took the mark
only while the call ran. See [Signing out](#signing-out) for the others.

A response ends as soon as its whole body arrived, and is stored right
after. The methods above and the next requests for the same response
wait for it (`clear` and `clearAuthorized` do not: a response that ended
before them and is not stored yet is not stored; for `clearAuthorized`,
one of an authorized request); call `flush` to wait
for every response being stored before you use the store directly
(`cache.store`) or check `cache.updates` and the log in a test. `close`
waits up to 5 seconds for them.

Each of these waits except that of `close` has a limit,
`responseTimeout` + `idleTimeout` (a request for the same response can
wait twice). A method that goes on after that time says so in the log (a
warning for `flush` and `close`), and a response that was read before the
call may then not be stored (the next request fetches it again):

- `remove`, `removeWhere`, `put` and `putStream`, and a response that
  invalidates stored ones (a 404 or 410, a successful unsafe request, a
  HEAD), keep the responses that are not stored yet from being stored, so
  that nothing they removed comes back and nothing replaces what was put.
- `remove`, `put`, `putStream` and a response that invalidates stored
  ones do so as well for a response for the same URL that was read while
  they waited, also when their wait ended in time.

Two things have no limit. When such a response is being written to the
store at that moment, a method that removes waits for it to end. And a
store whose commit never ends still holds everything that takes the
cache's write lock after it: `clear`, `clearAuthorized`, `put`, `trim`,
the commits of other responses and the end of `close`.

`prefetch` waits behind other requests for a connection and for the
response to be stored, returns whether the server answered with a 2xx
response (or a usable response was already stored), and never throws;
failures go to `onError` and the log. `prefetchWithInfo` returns the
metadata and throws instead. Background revalidations wait behind other
requests too.

`cache.updates` reports entries that were stored, updated, revalidated
(`notModified`), invalidated or evicted, including by background
revalidation and `put`. `clear` and `clearAuthorized` send a single
`cleared` change (`scope: all` or `authorized`) instead of one for each
entry. `cache.stats` counts hits, misses, revalidations, stale
responses and bytes; `resetStats()` starts again. The package sends
nothing anywhere.

A POST, PUT, PATCH, DELETE or other unsafe request answered with a 2xx or
3xx status invalidates the stored responses of its URL, and of the
`Location` and `Content-Location` URLs of the same origin.

## Files

`package:net_cache/io.dart` returns bodies as files, with an extension
taken from the `Content-Type` or the URL (or given), for widgets that need
a path:

```dart
final file = await cache.getFile(Uri.parse('https://example.com/movie'));
print(file.file.path); // .../<sha-256>-<version>.mp4

cache.download(Uri.parse('https://example.com/manual.pdf')).listen((p) {
  print(p.fraction);
  if (p.isDone) print(p.file!.file.path);
});
```

A returned file is not evicted for 24 hours (`protectFor`), or until
`release()` is called. When the response is fetched again with a new body,
the new body goes to a new file, and the returned one keeps its content
until `release()` is called, or until the next `getFile` that returns a
stored file, or the next trim (run every few hours), after `protectFor`
ends. It is deleted then (or when the store opens again, if it closed
meanwhile). Copy the file to keep it longer. It still counts toward
`maxBytes`, so the store can be over its limit while files are in use;
call `release()` when done. Cancelling the `download` subscription cancels
the download.

A 2xx response that is not stored as a file (`no-store`, larger than the
store, `AuthorizedStorage.none` or `memoryOnly`, a `MemoryStore`, ...)
still gives a file: a temporary one, outside the cache, with
`isTemporary: true` and the reason in `notStoredReason`. It is not reused
for other requests and does not count toward the store's size. **So a
`no-store` response is written to the device too.** When it must not be,
read the body as a stream with `cache.send` instead. `release()` deletes
the temporary file; files left over are deleted after 24 hours
(`temporaryFileLifetime`) by a later call, and when a `DiskStore` on the
same directory opens. `AuthorizedStorage.memoryOnly` does not change this:
`getFile` writes the body of such a response to a temporary file too.

`clearAuthorized` (which removes nothing in a shared cache) deletes the files
that `getFile` returned for authorized requests: a temporary file at once,
and a stored file with its entry, also while it is protected. `clear`
deletes every file that `getFile` returned. To free space and keep the
files that the app still uses, call `removeWhere` (or `remove`) instead: a
file that `getFile` returned stays until it is released, also when its
entry is removed (with `forSignOut` too: release the files of the user
who signs out). (While the store is within its limits, `trim` removes
only the entries not used for `maxUnusedAge`.) A `getFile` of an
authorized request that is still in progress when one of them starts
throws `NetCacheCancelledException`, and what it wrote is deleted before
the call returns; it does not start over with the headers it was given
(nor after a `removeWhere` with `forSignOut`: it throws as well where it
would; one with a `headersBuilder` counts as authorized there). A file
that cannot be deleted (one that a player holds open on Windows, for
example) goes to `onError` as a `NetCacheStoreException` with
`incompleteClear`, and deleting it is tried again at the next `flush`,
`clearAuthorized`, `clear` and `close`. The files that an earlier run left
without a `DiskStore` are not known to a sign-out: they go as other files
left over do. Without a `DiskStore`, temporary files go to
`net_cache_files` in the user's cache directory on Linux
(`$XDG_CACHE_HOME`, or `~/.cache`), where the system's temporary directory
is shared by every user, and in the system's temporary directory elsewhere
(of the user on macOS and Windows, of the app on Android and iOS). On
Linux only the user can open that directory; when the name is taken by
something else, or without a home directory, each run uses a new directory
that only the user can open in the system's temporary directory, and files
that a run left there are removed by the system's own cleanup of that
directory. Other statuses throw `NetCacheHttpStatusException` without
writing a file, and a file that cannot be written (for example on a full
disk) throws `NetCacheStoreException`.

## Video and audio players

Players such as the system players (AVPlayer, ExoPlayer) fetch media
themselves, without `package:http`. `package:net_cache/proxy.dart` starts
an HTTP server on the device (not on the web) that fetches through the
cache; give the player its URL instead of the media's:

```dart
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/proxy.dart';

Future<void> play(NetCache cache) async {
  final proxy = await NetCacheProxy.start(cache: cache);
  final playUrl = proxy.urlFor(
    Uri.parse('https://example.com/movie.mp4'),
    headers: {'authorization': 'Bearer <token>'},
  );
  // Give playUrl to the player, and close the proxy when no player
  // needs it any more.
  print(playUrl);
  await proxy.close();
}
```

Unlike `getFile`, playback starts before the download ends: the response
is streamed to the player while it is stored, and media that was played to
the end plays again without the network.

- **Safety.** The server listens on 127.0.0.1 only, on a port the system
  chooses. Each URL contains a random token (32 bytes from
  `Random.secure()`), and requests without it get 403, since other apps on
  the device can connect to the port. The token is the same in all the
  URLs of a proxy until a sign-out, which gives the proxy a new one (see
  **Signing out**). The origins of the URLs (a scheme, host and port with
  their headers) are numbered in order: whoever has one URL with the
  current token can ask the proxy for any path of any origin that it
  keeps, with its headers, also of the origins registered without headers
  before a sign-out. Give the URLs to the player only. The proxy fetches
  only from the origins registered with `urlFor` (or found in an HLS
  playlist), and `headers` stay in the proxy instead of the URL.
- **Signing out.** `clearAuthorized` and `clear` of the cache (of a shared
  cache, `clear` alone: `clearAuthorized` leaves them there) make the
  URLs that `urlFor` made before unusable, also those made without
  `headers`: the proxy takes a new token in the call. Stop the players of
  the previous user before the call. A player that still uses such a URL
  sees this: from the call on, the proxy answers its new requests with 403
  and sends nothing for them, and the proxy closes the connections of the
  requests for URLs made with `headers` that it had accepted before the
  call, once the call has removed the responses from the store. A download
  that another request of the app shares goes on for that request. After the
  call, nothing more is sent to the server for them, such as one that waited
  to be sent, a retry or a revalidation (but in a shared cache, whose
  requests that are not authorized ones go on until they are ended):
  [Signing out](#signing-out) says what becomes of the responses of
  requests in progress. Make the URLs anew, with the headers of the next
  user (and those without `headers` too), and use them when the call has
  returned.

  Headers that tell users apart but that the cache does not take for
  credentials (by default it takes `Authorization` and `Cookie`) need the
  `isAuthorized` of the cache as well (see [Signing out](#signing-out)):
  to the cache, the requests of such a URL are not those of a user, so
  `clearAuthorized` leaves what they stored: a request of the next user
  for that URL can get it.

  The proxy does not close the connections of the requests in progress for a
  URL made without `headers` (also of one that is being answered from a
  stored response of an authorized request). But one that still waits at the
  call gets a 502, and a video that the player stopped reading for 2 seconds
  or more can end when it is read on (see [Signing out](#signing-out));
  `onError` is not told of either. The URLs of the proxy in a playlist that
  one of them gets have the earlier token, and are refused. **HLS** below
  says which URLs of a playlist get the headers of the playlist
  (`headersForOtherHosts`). The responses of those that do not are not those
  of an authorized request, so `clearAuthorized` leaves them, and `clear`
  removes them.
- **URLs.** A proxy URL is
  `http://127.0.0.1:<port>/<token>/<origin>/<path>?<query>`, with the
  original path and query, so relative URLs in playlists and manifests
  point to the proxy too.
- **Ranges.** A request for the whole body is a cached fetch: no
  `Range`, `bytes=0-`, or a range from 0 to the end of the body when an
  earlier response told the length (players ask for one after a probe
  such as `bytes=0-1`). When the player disconnects, the fetch is cancelled
  (unless another request shares it), and the next request starts from
  the beginning. Other ranges come from a complete stored body, or go to
  the server unchanged and are not stored.
- **HLS.** Playlists (by their `Content-Type`, or a body that starts with
  `#EXTM3U`) are returned with their segment, playlist and `URI`
  attribute URLs pointing to the proxy. Key URLs (`EXT-X-KEY`,
  `EXT-X-SESSION-KEY`) point to the server, so keys never pass through
  the proxy or reach the disk. The cache stores the original playlist, and
  live playlists are fetched again as their `max-age` allows. URLs on
  another origin (another scheme, host or port) are fetched without the
  playlist's headers unless `headersForOtherHosts` is true, and headers of
  an https playlist are never sent to an http URL. The proxy keeps the
  1,024 origins (with their headers) used last; URLs made for older ones
  are refused with 403. A playlist that a redirect led to is stored under
  the URL that was asked for, and when it comes from the cache, its URLs
  are resolved against that URL, not against the one that the redirect
  led to. When the redirect of a playlist that you pass to `urlFor` leads
  to another folder or host, pass the URL that the redirect leads to
  instead, with only the headers that its host should get. When a
  playlist that another playlist names is redirected that way, this does
  not help: from the cache, its URLs are asked for at the wrong place
  (most often with a 404).
- **Other formats.** DASH and other manifests are not rewritten: their
  relative URLs go through the proxy, but absolute URLs go to the server
  directly and are not cached. DRM license requests do not go through the
  proxy.
- **Resuming the app.** On iOS, a listening socket can stop working while
  the app is in the background. Call `ensureRunning()` when the app
  resumes; it listens again, on another port when the old one is taken
  (then `onRestart` gets the new port, and URLs from `urlFor` change). In
  Flutter:

<!-- no-check -->
```dart
AppLifecycleListener(onResume: () => proxy.ensureRunning());
```

Plain HTTP to 127.0.0.1 is blocked by default on iOS 17 and macOS 14
and later (App Transport Security no longer allows IP addresses), and on
Android 9 to 16 for apps targeting API 28 or later (from Android 17, a
default configuration allows it for localhost when the app defines none).
A macOS app in the App Sandbox also needs an entitlement to accept
connections. Without the settings below, the player does not play (it
reports a network error).

- **iOS and macOS:** in `ios/Runner/Info.plist` and
  `macos/Runner/Info.plist`:

  ```xml
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
  ```

- **Android (apps targeting API 28 or later):** in
  `android/app/src/main/res/xml/network_security_config.xml`, referenced
  by `android:networkSecurityConfig="@xml/network_security_config"` on the
  `<application>` element of `AndroidManifest.xml`:

  ```xml
  <network-security-config>
    <domain-config cleartextTrafficPermitted="true">
      <domain includeSubdomains="false">127.0.0.1</domain>
    </domain-config>
  </network-security-config>
  ```

- **macOS, also:** in `macos/Runner/DebugProfile.entitlements` and
  `macos/Runner/Release.entitlements` (Flutter's template has
  `network.server` only in `DebugProfile.entitlements`, and
  `network.client` in neither):

  ```xml
  <key>com.apple.security.network.server</key>
  <true/>
  <key>com.apple.security.network.client</key>
  <true/>
  ```

`close()` stops the server and the requests in progress.

## Network behavior

- **Coalescing.** Requests for the same response at the same time share
  one network request. Cancelling one does not affect the others; the
  download stops when all are cancelled. A request made after
  `clearAuthorized`, `clear` or a `removeWhere` with `forSignOut` was
  called shares none with those made before (see
  [Signing out](#signing-out)).
- **Limits.** At most 6 requests per host and 12 in total run at once; a
  cancelled request leaves the queue without being sent.
- **Flow control.** When every reader of a download has 4 MB received
  and not yet read, the download pauses until one reads on, so a player
  that buffered enough does not fill the memory. After 2 seconds paused,
  it gives up its place in the limits, so other requests to the host go
  on. A 200 that can be continued (`Accept-Ranges: bytes`, a strong
  validator, no `Content-Encoding`) also closes its connection, and
  continues with `Range` and `If-Range` when read again. The
  continuation must be a 206 to the end of the body, or a 200 with the
  same validator, whose part already received is downloaded again and
  skipped; otherwise the body fails with `NetCacheNetworkException`.
  Another body keeps its connection until it is read or cancelled. On
  the web, every body keeps its connection: `If-Range` would make a
  cross-origin request need CORS permission from the server. A body that
  keeps its connection frees a place in the limits but not in the HTTP
  client's own limit of connections per host (NSURLSession's
  `httpMaximumConnectionsPerHost`; 6 in browsers; both over HTTP/1.1
  only): over HTTP/1.1, once that limit is reached,
  another request to the host waits until a paused body is read or
  cancelled, and fails with `NetCacheTimeoutException` when
  `responseTimeout` passes first. With net_http, the option
  `NativeHttpOptions(maxConnectionsPerHost: ...)` raises it on iOS and
  macOS. When one reader stops while another reads on, the one that
  stopped holds at most 8 MB: after that, it reads the rest from the
  store once the response is stored, and fails with
  `NetCacheNetworkException` when it is not.
- **Timeouts.** `responseTimeout` until the response headers arrive, and
  `idleTimeout` while the body stalls. Both fail with `NetCacheTimeoutException`.
- **Cancellation.** Pass `abortTrigger` (or send an `http.AbortableRequest`):
  the request is aborted with the client's abort support, and the response
  is not stored.
- **Interrupted downloads.** A download that stops before its end (the
  connection drops, it times out or it is cancelled) starts from the
  beginning at the next request: nothing that arrived is kept.
  `ResumeOptions`, and the partial bodies of a store
  (`CacheStore.keepsPartialBodies`), have no effect. A `DiskStore`
  deletes the partial bodies that an earlier version kept when it opens;
  the cache removes those of a store of your own at `clear` (at
  `clearAuthorized`, those of authorized requests) and at the first
  `trim`, which the app calls or a request starts: the first one made a
  minute or more after the cache was first used.
- **Retries.** With `RetryOptions(maxRetries: n)`, network errors,
  timeouts, 408, 429, 500, 502, 503 and 504 are retried for GET, HEAD and
  OPTIONS, with exponential backoff, jitter and `Retry-After`. PUT and
  DELETE are retried only with `retryPutAndDelete: true`; POST and PATCH
  only with `retryWithIdempotencyKey: true` and an `Idempotency-Key`
  header. A request whose body is a stream is never retried. A
  `Retry-After` longer than `RetryOptions.maxDelay` (30 seconds by
  default) returns the response instead of waiting. When a stale response
  can stand in for a failure (offline, or within `stale-if-error`), it is
  returned at once without retries; `revalidate` and `reload` retry, then
  fail.
- **Offline.** When the server cannot be reached or times out, a stale
  response is returned (`source: staleIfError`, `staleReason: offline`),
  unless the response has `must-revalidate`, `no-cache` or `no-store`.
- **Compression.** Bodies are stored decompressed; `Content-Encoding` and
  `Content-Length` are not stored, and a body is checked against
  `Content-Length` only when it was not compressed.
- **Redirects** are followed by the client; the final response is stored
  under the original URL.

Errors are `ClientException`s: `NetCacheNetworkException`, `NetCacheTimeoutException` and
`NetCacheCancelledException`. Statuses other than 2xx are returned as responses
(`getBytes` and `getFile` throw `NetCacheHttpStatusException`). A failure to write the
store never fails a request; it goes to `onError`.

## Logging

By default, warnings and errors go to `dart:developer` `log` under the
name `net_cache`. Expected network errors and HTTP errors are logged at
`info`, so they do not show by default. Set `logLevel` and `onLog` to
change that:

```dart
final cache = NetCache(
  logLevel: LogLevel.info, // none, error, warning, info, debug
  onLog: (record) => print(record),
);
```

A `NetLogRecord` has the level, message, package name, time, error and
stack trace. `net_image` uses the same levels and record (package name
`net_image`), and `net_http` has settings of the same form. In `dart:developer`, every package uses level
1000 for errors, 900 for warnings, 800 for info and 500 for debug. A
`DiskStore` takes its own `logLevel` and `onLog` for its own warnings: a
fallback to memory, a file that could not be deleted, a directory whose
owner could not be checked, an index that could not be written anew, a
clear that failed, data that could not be decrypted (damaged records of
its index go to its `onError`).

The logs (warnings too) and the errors given to `onError` contain the
full URLs of the requests (their query included), and the warnings of a
`DiskStore` contain the path of its directory: remove them before you
send logs elsewhere.

## Standards

The cache is a private cache as defined by
[RFC 9111](https://www.rfc-editor.org/rfc/rfc9111), or a shared cache with
`shared: true`, with
[RFC 5861](https://www.rfc-editor.org/rfc/rfc5861) and
[RFC 8246](https://www.rfc-editor.org/rfc/rfc8246), and answers range
requests as in [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110#section-14).
Among others:

- Only GET responses are stored, and POST responses when the request
  asks for it (see [Read-only POST](#read-only-post)); HEAD updates the
  headers of a stored response. Other methods are sent as they are, and an
  unsafe request (POST, PUT, PATCH, DELETE or another) answered with a 2xx
  or 3xx status invalidates the stored responses of its URL.
- 200, 203, 204, 300, 301 and 308 are stored without explicit freshness
  (with heuristic freshness); other statuses only with `max-age` or
  `Expires` (or `s-maxage` in a shared cache). A 404 or 410 without
  explicit freshness is remembered in memory for a minute
  (`errorCacheDuration`), so that repeated requests to the same URL do not
  reach the server; `revalidate` and `reload` skip it, and `contains` and
  `entries` do not list it. A 404 or 410 removes the stored response.
- `max-age` wins over `Expires`; an invalid `Expires` means already
  expired; `max-age=0` means revalidate before each use. The age follows
  section 4.2.3: a device clock that is behind does not keep responses
  fresh for longer; one that is ahead makes them stale sooner, never
  stale responses fresh.
- A response served from the cache without asking the server has an `Age`
  header with its current age in seconds (sections 4 and 5.1), replacing
  the stored one. Network and revalidated responses keep the `Age` the server
  or a proxy sent. No `Warning` header is added; use `cacheInfo` in code.
- Revalidation sends `If-None-Match` and `If-Modified-Since`; a 304
  updates the stored headers; a 304 with another `ETag` triggers a full
  request.
- `immutable` (RFC 8246) needs nothing more: a fresh response is never
  revalidated, with or without it, and `CachePolicy.revalidate` and
  `reload` ask the network whatever it says.
- `Vary` keeps one entry per variant; `Vary: *` is never matched.
- `private` responses are stored; `s-maxage` and `proxy-revalidate` are
  ignored, unless the cache is shared.
- A request with a single byte range (`Range: bytes=a-b`, `bytes=a-` or
  `bytes=-n`) is answered with a 206 from the stored body whenever a GET
  would use it (fresh, after a 304, or stale where allowed), with
  `Content-Range` and `Content-Length`. A range outside the body gets a
  416 with `Content-Range: bytes */<length>`. A stored response that
  must be revalidated is revalidated whole: after a 304 the range comes
  from the stored body, and a new 200 is stored while the range is
  returned from it. With nothing stored, the request goes to the server
  as it is, and its 206 is not stored.
- Several ranges, units other than `bytes` and `If-Range` go to the
  server as they are.

Not supported: storing 206 responses (ranges are never pieced together
into a body, except to go on with a download that paused: see "Flow
control" in [Network behavior](#network-behavior)) and answering several
ranges at once (`multipart/byteranges`).

### Shared cache

A server that answers many users (an API gateway or a server-side
renderer, for example) can cache upstream responses with a shared cache:

```dart
final cache = NetCache(shared: true);
```

Keep the default (`shared: false`) in an app whose users sign in: this setting
is for a server that answers many users. When the HTTP client of the server
adds the credentials of a user, the headers given to the cache do not show them:
keep these requests out of the cache (see
[Credentials that the cache cannot see](#credentials-that-the-cache-cannot-see)).

A shared cache returns a stored response to anyone, so it follows the
rules of RFC 9111 for shared caches:

- `s-maxage` takes precedence over `max-age` and `Expires`, and, like
  `proxy-revalidate`, means the response is never served stale (not even
  offline or after an error).
- `private` responses are not stored (`NotStoredReason.private`).
- A response to an authorized request (see `isAuthorized`) is stored only
  with `public`, `s-maxage` or `must-revalidate`
  (`NotStoredReason.authorized` otherwise). `storeAuthorizedResponses` does
  not apply, and `clearAuthorized` removes nothing. At a sign-out, the
  requests in progress go on, but for the authorized ones: one that waits
  ends with a `NetCacheCancelledException`, also at a `clear`. To free room
  only, call `removeWhere((_) => true)` in place of `clear`: the requests
  in progress go on.
- `Set-Cookie` is never stored, even with `storeSetCookie: true`.
- Responses that a private cache stored in the same store are returned
  only when a shared cache could have stored them.

## On the web

- The browser has its own HTTP cache under `fetch`. It turns 304 responses into
  200 responses, so `revalidated` is not always reported, and the browser's
  cache may answer before `net_cache` asks the network. `clearAuthorized` and
  `clear` do not empty it: after a sign-out, it can answer a request of the next
  user with a response that it stored for the previous one. In Chrome, a
  response with a `max-age` did so for a request with another `Authorization`
  header or another cookie, and the request did not reach the server; with
  `Vary: Authorization` (for cookies: `Vary: Cookie`) or `Cache-Control:
  no-store` on the response, the request reached the server. Have the server
  send one of the two with the responses that differ by user (a `Vary` that
  names the header with the credentials), `no-store` when the browser adds the
  credentials: with `Vary: Cookie`, the browser's cache still answers when the
  same cookie stays after the session has ended. What the browser stored before
  the server sent one of them stays there, and is still returned while it is
  fresh, without a request to the server: give these answers a new URL then.
- CORS hides response headers such as `ETag`, `Date`, `Age` and `Vary`
  unless the server lists them in `Access-Control-Expose-Headers`.
  Without `Date` and `Age`, ages count from when the response arrived;
  without `Vary`, variants are not told apart. `Last-Modified`,
  `Cache-Control` and `Expires` are always visible.
- Conditional headers can trigger a CORS preflight, so the cache does not
  send them on the web by default (`conditionalRequests: true` turns them
  on) and leaves revalidation to the browser.
- `BrowserClient` cannot set the `fetch` cache mode, so `revalidate` and
  `reload` cannot make the browser skip its own cache: a response the
  browser still holds as fresh comes from the browser's cache. With
  `conditionalRequests: true`, a request with `If-None-Match` or
  `If-Modified-Since` bypasses the browser's cache (the Fetch standard
  treats it as `no-store`), at the cost of a preflight for cross-origin
  URLs. A client that sets the cache mode itself can be passed as
  `client`.
- The default store is a `MemoryStore`. When the server sends good
  `Cache-Control` headers, the browser's cache keeps responses across
  visits. A 200 whose body is the same as the stored one (as when the
  browser turned a 304 into a 200) is reported as
  `CacheChangeType.notModified`.
- `IndexedDbStore` from `package:net_cache/web.dart` keeps responses in
  the browser's IndexedDB, so that they survive reloads (JavaScript and
  WebAssembly):

  <!-- no-check -->
  ```dart
  import 'package:net_cache/web.dart';

  final cache = NetCache(store: IndexedDbStore(maxBytes: 50 * 1024 * 1024));
  ```

  Do not keep the responses of users who sign in with cookies there: see
  [Credentials that the cache cannot see](#credentials-that-the-cache-cannot-see).

  - The index (metadata and headers) is read once and kept in memory;
    each body is an `ArrayBuffer`, written with its index record in one
    transaction. Access times are written in batches.
  - The limit is `maxBytes` (50 MB by default) or what
    `navigator.storage.estimate()` says is available, whichever is
    smaller. When the browser refuses a write for lack of space, the store
    removes its least recently used entries and tries once more; if that
    fails too, the response is returned without being stored (logged at
    `info`). The store does not ask for persistent storage, so the browser
    may delete it when space is low.
  - Tabs of the same site share the database. Each tab keeps its own copy
    of the index, which does not follow the other tabs' writes: an entry
    whose body another tab removed is a miss and leaves the index. When
    another tab upgrades the database, the store closes it and opens it
    again.
  - A sign-out reaches every tab. Before `clearAuthorized` removes, the
    store reads the index of the database again, so that the call also
    removes what the other tabs stored since this tab read it (tabs that
    have closed since too). With 1,000 entries, this took 93 to 127 ms
    (in Chrome 158, compiled to JavaScript, on the Linux VM of
    [Performance](#performance) with nothing else running), and 787 to
    863 ms with 10,000, in slices. `clear` empties the database, with
    what every tab stored.
  - When the call starts, the store tells the other open tabs of the
    site whose store uses the same database (with a
    [`BroadcastChannel`](https://developer.mozilla.org/en-US/docs/Web/API/Broadcast_Channel_API)).
    Each of them signs out as well, and its `updates` get a `cleared`
    change: at a `clearAuthorized`, it no longer returns what it holds in
    memory of the user, and removes what its copy of the index lists of
    authorized requests (a cache with `shared` removes nothing then, as at
    its own `clearAuthorized`); at a `clear`, it forgets its copy of the
    index and what it holds in memory. A request that it starts once it
    learnt of the call waits for its removal, as during a sign-out of its
    own. The other tab can sign out in more than one step, though, and tells
    each. So an authorized request made in the first 2 seconds can still end
    with a `NetCacheCancelledException`. So can any request made before this
    tab learnt of the call (while it opens, for example), or later, when
    those steps take longer: make it again. (Another `NetCache` of the page on
    the same database learns of the call in the same way.) The call does not
    wait for the
    other tabs: until the message reaches a tab, it may still answer from what
    it holds in memory, and a request made there may share a download with one
    made before the call (also in a cache with `shared`). A tab that Chrome
    froze in the background runs no timers (see the
    [Page Lifecycle API](https://developer.chrome.com/docs/web-platform/page-lifecycle-api));
    in Chrome 158, such a tab (frozen through the DevTools protocol) ran
    no database callbacks either, still got the message at once, and
    removed once it ran again. Where the browser gives no
    `BroadcastChannel` (some browsers released before March 2022, such as
    Safari before 15.4), the other tabs learn of nothing: one that stays
    open can still answer with what it holds in memory, and share such a
    download, until it signs out itself or is loaded again. What such a
    tab stores of authorized requests after the call stays in the
    database, as does a write of an authorized request that another tab
    ends after the call read the index again, when that tab closes before
    the message reaches it: the next `clearAuthorized` or `clear` removes
    it. After a `clear`, a write that another tab ends after the database
    was emptied and before the message reaches that tab stays there too,
    also while the tab stays open (it forgets its copy of the index then):
    the next `clear` removes it (and the next `clearAuthorized`, when it
    is of an authorized request).
  - When IndexedDB cannot be used (disabled, blocked, some private
    windows), the store works in memory, with a warning and a call to
    `onError`; `await store.isAvailable()` tells which. What earlier
    page loads stored in the database is emptied at a sign-out only when
    the database can be opened then: see
    [A sign-out while the store works in memory](#a-sign-out-while-the-store-works-in-memory).
  - It takes a `cipher` like `DiskStore` (see [Encryption](#encryption)).

## Disk store

Give the store a directory of its own. Once it uses a directory, it
deletes from the folders that it uses there (`data`, `files`, `headers`,
`partial`, `tmp`) the files that are not its own when it opens (in `tmp`
and `files`, folders too), and at a clear all that `data` and `headers`
hold and the files in `partial`. It does not use a directory that no store
has used yet (it has no `index` file) when it holds an `index` that is not
a file, or when one of these folders is not a folder, or holds a folder or
a file whose name is not of the forms of its files: it deletes nothing
there (it writes only its lock file, `lock`), and its operations throw a
`NetCacheStoreException` that names the folder (with, when it holds what
is not the store's, how many such items there are and the name of one;
with `fallbackToMemory`, the store works in memory). Give the store a
directory of its own then, or empty that folder (or move away what is not
a folder, or the `index`). The files that a system writes in the folders
that it shows (`.DS_Store`, those whose names start with `._`, `Thumbs.db`
and `desktop.ini`) do not count: the store deletes them as it deletes the
other files there.

- Bodies are files named by the SHA-256 of the key and a version, and
  the full response headers of each entry are in a small file of their
  own, read together with the body. Memory and the append-only index hold only what caching
  decisions need (the key and URL, the status, the headers that
  freshness, validation and `Vary` use and the `Content-Type`, times,
  size), a few hundred bytes per entry.
- Each index record has a length and a checksum, so a record cut off by
  a crash is dropped. The index is compacted when it has more than twice
  the records it needs plus 1,000; reads and writes continue meanwhile.
- The index file is synced to the device (`fsync`; `FlushFileBuffers`
  on Windows) at `flush`, at `close` and at a sign-out (see
  [Signing out](#signing-out) for the limits), and a new index file
  before it takes the place of the index; not at the flushes that the
  store starts by itself after a change. Bodies and their files of
  headers are not synced: after a power loss, an entry whose body file
  is missing or has another length than stored, or whose file of
  headers is missing, empty or cut off, is not returned, and the
  response is downloaded again.
- After a write to the index file that failed (a full disk), or when the
  file cannot be opened again to add to it, nothing is added to that
  file: the next flush writes the index anew from the entries in memory,
  in the steps of a compaction. Not to return a response that was removed
  comes before keeping what is stored: until the index can be written
  anew, what is stored is known in memory only, and is downloaded again
  if the app ends before. While that fails, the store tries again by
  itself:
  - First after `flushDelay`, then at intervals that double, of 1 second
    at least and 60 seconds at most, and after that when the store
    changes next.
  - `flush`, a sign-out and `close` try at once; an attempt of theirs
    that fails widens the interval too, and the store goes on from there.
    The failure of a flush goes to the `onError` of the store when the
    store had started that flush by itself (or when it is the flush of
    `close`), to the `onError` of the cache when `flush()` or
    `clearAuthorized()` of the cache had, and only to the caller when the
    app had called `flush()` of the store itself. A `flush`, a sign-out or
    a `close` that was waiting for a write of the index when that write
    failed writes the index anew before it returns; when that fails too,
    its own failure goes the same way. A flush that the store had started
    by itself and that was waiting returns without trying: the store's
    own flush writes the index anew at its next attempt (see the first
    point above); when that fails, the `onError` of the store gets it.
  - The store flushes again in the same way after a flush that could not
    tell whose the directory is (its owner file could not be read), while
    something waits to be written.
  - Once these flushes of the store itself have ended, the next change is
    flushed after the longest interval, once; a flush that worked makes
    the interval `flushDelay` again.

  A program does not end while such a flush waits (about two minutes in
  all): command-line tools and tests call `close()` before they end.
- Files of removed entries are deleted in the background, a few at a
  time, so evicting many entries does not wait for each file. `flush()`
  and `close()` wait for these deletes.
- Writes go to a temporary file that is renamed into place; a damaged
  index record or a missing body or headers file is discarded (and
  downloaded again) instead of failing.
- Each version of an entry has its own body and headers files. Storing
  an entry again writes new files and leaves the version before whole: a
  response read from the store gets the headers and the body of the
  version it started with, also when the entry is stored again or
  removed before its body is read. The files of a version are deleted
  when no read uses them (and, for a replaced version, once the index
  file has the new one, so that an app that ends meanwhile still finds
  the version before, or at once when the entry is removed). A response
  whose body is dropped unread gives
  them back when it is garbage-collected; read or cancel bodies to free
  them at once.
- One store per directory: a second store fails with `NetCacheStoreLockedException`, or,
  with `fallbackToMemory: true`, works in memory, logs a warning and calls
  `onError`; `await store.isDiskAvailable()` tells which. Within an
  isolate, a list of open directories catches a second store (and keeps the
  lock file open once, because closing any handle of it would release a
  POSIX lock). Between processes, a file lock does. A second store of this
  isolate waits for a store whose `close` started (from the start of the
  `close` of its cache; also for one that took the directory while it
  waited, and is closing) until it released the directory, 10 seconds at most
  in all, and then fails as above. A store whose `close` started before it
  took its directory is not waited for: the second store can take the
  directory first. On Android, iOS, macOS and Linux the file lock is per
  process, so it cannot tell isolates of one app apart: give each isolate its
  own directory and its own cache.
- During development on Windows, a hot restart can leave the old isolate
  holding the lock until the app restarts; with `fallbackToMemory: true`
  the store works in memory meanwhile, and the warning says why.
- The operating system may delete a cache directory when space is low,
  also while the app runs. The store then makes its directories (and its
  index) again: the responses being written at that moment are passed on
  but not stored (`onError` gets the errors), and the entries whose files
  went are downloaded again. Closing the store restores nothing: a
  directory that was deleted stays deleted. On Android, iOS, macOS and
  Linux the store locks the directory again, and works in memory until
  the app restarts if a store of another process holds it now (or it
  cannot write its owner file there, as on a full disk, or a `clear`
  cannot lock it again, which then fails, with `incompleteClear` when
  files of its own could not be deleted):
  - It stores nothing more in the directory, deletes each file of its
    own entries and writes there (no file that the other store wrote; an
    entry of this store that the other took from the index is then
    downloaded again; those that cannot be deleted are tried again, see
    [A sign-out while the store works in memory](#a-sign-out-while-the-store-works-in-memory)),
    and passes on the responses being written without storing them.
  - This starts once the store finds the directory gone or another
    store's: at an operation that fails on a missing file, or before it
    writes its index (within `flushDelay` after a change) or clears.
  - Until then, if the other store made the directories again first, this
    one may still write files there; they have names of their own, and it
    deletes them when it falls back.
- Native HTTP clients work only in the isolate that created them; create a
  client and a cache in each isolate.

### A sign-out while the store works in memory

A `DiskStore` that works in memory since it opened (with
`fallbackToMemory: true`, its directory held by another store or not
usable at that moment) did not read what earlier runs stored in the
directory, and its removals do not reach it. So at `clearAuthorized` and
`clear` of the cache, the store tries to take the directory, as opening it
does, and deletes all that earlier runs stored there, whatever the call:
the responses of requests that were not authorized too. It then gives the
directory up, and works in memory until the app restarts. `remove` and
`removeWhere` do not do this, except `removeWhere` with `forSignOut`
(part of a sign-out), which does it as `clear` does. A store of this
isolate that opens the directory meanwhile waits for that deletion (and the
deletion waits for a store of this isolate that is closing the directory, 10
seconds at most); a store of another process that opens it then cannot take
it, and works in memory (or throws) as when another store holds it. A
`DiskStore` without `fallbackToMemory` (the default) that cannot open its
directory does the same at those calls; it keeps no entries (a removal finds
none), and its other operations throw what opening threw (a
`NetCacheStoreLockedException` when another store holds the directory),
so `onError` gets those errors during the call too, and `clear` throws
what the clear of the store throws, as it does for any store.

When the store cannot take the directory (another store still holds it,
or there is no directory at its path then, as on storage that is not
mounted: it can come back with what earlier runs stored there), or cannot
delete its index file or a file of an earlier version that describes the
part of an interrupted download, that does not make the call throw: the
`onError` of the cache gets a `NetCacheStoreException` whose
`incompleteClear` is set.
The store tries again at the next `clearAuthorized` or `clear`, and when
it closes (the `onError` of the store gets a failure then). If the app
ends before one of them worked, the next run that can use the directory
finds those responses. The other files there (bodies, headers) are no
longer named by anything once those two kinds are gone: those that cannot
be deleted are told to the `onError` of the store, with their number, at
each such deletion, and the next store that opens the directory deletes
them while it opens.

An `IndexedDbStore` that could not open its database does the same with
the database: at those calls it opens it, if it can at that moment, and
empties it (for every tab of the site), and it works in memory until the
page reloads. It tells the other tabs of those calls, and learns of
theirs, as a store that uses the database does (see
[On the web](#on-the-web)); a `removeWhere` with `forSignOut` empties it
too, and is told to the other tabs as a `clear`, so that they empty their
caches as well.

A store that left its directory while it ran deletes the files of its
entries there, those of earlier runs included, and no other file (the
directory may be another store's now). Those that could not be deleted
then are tried again at each `flush`, `clearAuthorized` and `clear`, and
when it closes; while some are left, the `onError` of the cache gets an
error with `incompleteClear` at `clearAuthorized` and `clear` (a `flush`
tells nothing; a warning in the log of the store tells of each file the
first time, and of their number at a later `flush` or close; the store of
the default disk cache of `net_image` has its log turned off). When both
files of an entry stay, a later run that can use the directory may find
that response. An entry whose files it deleted is still named in the
index file there, which it does not delete: a later run that can use the
directory can list it in `entries()`, with its URL, until it is first
read; its response is not returned. A body file that a reader still
reads is deleted when the reader has read it or let go of it, with no
warning. If the app ends before that, the file stays, and a later run
does not find it as a response.

`isDiskAvailable()` (`isAvailable()` of an `IndexedDbStore`) returns false
for all of these stores, and does not throw. When the `onError` of the
cache gets an error with `incompleteClear` during a sign-out, the app has
to note, in storage of its own that outlasts a restart, that the sign-out
did not reach what earlier runs stored, and to call `clearAuthorized` at
the next start, before it sends a request. A store that could not open its
directory gives that error at each sign-out while there is no directory at
its path, since it cannot tell whether one comes back with what earlier
runs stored: the call of `clearAuthorized` at the next start is all it
takes. A `removeWhere` with `forSignOut` tells the `onError` of the cache
of such a failure only when its test matched an entry that the store holds
in this run (none of what earlier runs stored, for these stores); the
`onError` of the store gets it when the store closes. And
`clearAuthorized` does not remove what such a call is for: when a sign-out
uses one, note it as well when `isDiskAvailable()` is false after it, and
call it again at the next start with the same test (or call `clear`).

All of this goes through `CacheStore.beforeClear`, which the cache calls
on its store. A store of your own that wraps a `DiskStore` or an
`IndexedDbStore` has to pass that call on: one written for an earlier
version does not, and then neither deletes nor tells anything. With such
a store, treat `isDiskAvailable()` that is false after a sign-out as a
sign-out that did not reach what earlier runs stored, as above. It has
to pass `CacheStore.clearsDone` on as well, which the cache calls once
its removals are written: without it, a `DiskStore` keeps the file
`pending-clear` of a removal (see [Signing out](#signing-out)) until its
next start, which removes that scope again, and what was stored after
the sign-out in that scope is downloaded again. And it has to pass
`CacheStore.clearedElsewhere` on, through which an `IndexedDbStore` tells
the sign-outs of the other tabs: without it, the cache of this tab does
not sign out with them (see [On the web](#on-the-web)). See
[Custom stores](#custom-stores) for `CloseAwareStore`, which one that
wraps a `DiskStore` implements too.

### Encryption

With a `cipher`, a `DiskStore` encrypts what it writes: the bodies, the
response headers, and each record of its index (which holds the URLs and
validators). Its file names are an HMAC-SHA256 of the entry ids, without
extensions, so they do not tell which URLs were cached. An
`IndexedDbStore` with a `cipher` does the same with its records and their
keys. Each encrypted body (and headers file of a `DiskStore`) starts,
before encryption, with a digest of its entry id: data moved from one
entry to another fails to read, and the entry is removed like one that
fails to decrypt. The memory layer and `MemoryStore` keep their data in
memory unencrypted.

`net_cache` has no encryption of its own: the app implements
`StoreCipher` with the algorithm and the key it chooses.

- Use authenticated encryption, such as AES-GCM with a new random nonce
  for each call, so that changed or damaged data fails to decrypt instead
  of being read wrong. Encrypt bodies in chunks (for example of 64 KB,
  each with its own nonce and tag, numbered, the last one marked), so that
  a body is decrypted as it is read and a reordered or cut off body fails.
- Keep the key and the `nameKey` in the operating system's secure storage
  (the Keychain on iOS and macOS, the Android Keystore), never in the app
  or next to the cache.
- Change `id` with the key or the algorithm: a store opened with another
  `id`, or without a cipher after one, empties its directory.
- `encrypt` and `decrypt` handle an index record or a headers file at a
  time and are called synchronously, often: they need a synchronous, fast
  implementation. The bodies go through `encryptStream` and
  `decryptStream`.
- Data that fails to decrypt is a miss: the entry is removed, with a
  warning in the log, and downloaded again. A body of more than 256 KB is
  decrypted as it is read, so a failure after its start ends the body with
  a `NetCacheStoreCorruptedException` (the entry is removed as well).
- The byte limit counts the encrypted sizes. A range of a stored body is
  decrypted from the start of the body. `getFile` returns a decrypted
  temporary copy (`NotStoredReason.encrypted`), which is unencrypted on
  disk until it is released or expires.

<!-- no-check -->
```dart
final class AesGcmCipher extends StoreCipher {
  AesGcmCipher(this._key, this.nameKey, {required this.id});

  final Uint8List _key; // From secure storage.

  @override
  final String id; // Such as 'aes-gcm-256:2026-12'.

  @override
  final List<int> nameKey; // 32 random bytes, also from secure storage.

  @override
  Uint8List encrypt(Uint8List data) => ...; // Nonce, ciphertext and tag.

  @override
  Uint8List decrypt(Uint8List data) => ...; // Throws on a wrong tag.

  @override
  Stream<List<int>> encryptStream(Stream<List<int>> body) => ...;

  @override
  Stream<List<int>> decryptStream(Stream<List<int>> encrypted) => ...;
}

final cache = NetCache(
  store: DiskStore(
    directory,
    maxBytes: 200 << 20,
    cipher: AesGcmCipher(key, nameKey, id: 'aes-gcm-256:1'),
  ),
);
```

Encryption costs what the cipher costs for each body read and written,
plus one call of `encrypt` or `decrypt` for each index record and headers
file (see [Performance](#performance)). A large encrypted index is
read in another isolate when the cipher can be sent to one and works
there, and otherwise on the app's isolate in short steps.

## Performance

Measured with the benchmarks in `benchmark/`, compiled ahead of time with
Dart 3.14: on a Linux cloud VM (Intel Xeon 2.10 GHz, 4 vCPUs, 15 GB of
memory), and as profile builds on a Galaxy A53 5G (Android 14) and an
iPhone SE (3rd generation) (iOS 18.7.1). Each entry has a 55-character URL
and six typical response headers. Times are the medians of 3 runs, each
the median of its repeated measurements (for the slices, see [Pauses of
the event loop](#pauses-of-the-event-loop)). The figures of this section
were measured with version 0.2.1, which syncs the index file to the device
at `flush`, `close` and the sign-outs, and a new index file before it
takes the place of the index (see [Disk store](#disk-store)).

| Index | 1,000 entries | 10,000 entries | 50,000 entries |
| --- | ---: | ---: | ---: |
| Load when the store opens, Linux VM | 6.1 ms | 46 ms | 234 ms |
| Load when the store opens, Galaxy A53 5G | 14 ms | 120 ms | 515 ms |
| Load when the store opens, iPhone SE (3rd generation) | 4.3 ms | 37 ms | 202 ms |
| Memory | 0.4 MB | 4.0 MB | 19.4 MB |
| Memory per entry | 459 B | 423 B | 408 B |
| Index file | 0.3 MB | 3.3 MB | 16.7 MB |

The memory is the same on the three machines. It grows with the length of
the URL and of the stored headers, about one byte per character: with a
signed URL of several hundred characters, an entry takes more than 500 B.

| Operation | Linux VM | Galaxy A53 5G | iPhone SE (3rd generation) |
| --- | ---: | ---: | ---: |
| Metadata lookup on a hit, among 100 recently used entries | 1.1 µs | 1.5 µs | 1.0 µs |
| Metadata lookup on a hit, any of 10,000 entries | 2.4 µs | 3.4 µs | 2.0 µs |
| For reference: a lookup in a `Map` of the same keys, the same 100 entries | 0.01 µs | 0.02 µs | 0.01 µs |
| For reference: a lookup in a `Map` of the same keys, any of 10,000 entries | 0.02 µs | 0.04 µs | 0.02 µs |
| For reference: the same lookup, awaited | 0.09 µs | 0.22 µs | 0.14 µs |
| Hit read from disk, 50 KB body | 0.43 ms | 1.7 ms | 0.46 ms |
| For reference: reading the 50 KB file alone | 0.17 ms | 0.67 ms | 0.19 ms |
| Hit read from disk, 500 KB body | 0.98 ms | 2.4 ms | 0.81 ms |
| For reference: reading the 500 KB file alone | 0.61 ms | 1.3 ms | 0.42 ms |
| Hit read from disk, 5 MB body | 3.8 ms | 17 ms | 3.4 ms |
| For reference: reading the 5 MB file alone | 4.0 ms | 15 ms | 1.7 ms |
| Write of a new 50 KB entry | 0.47 ms | 1.9 ms | 1.1 ms |
| Write to a full store of 5,000 entries, median | 0.39 ms | 1.9 ms | 1.1 ms |
| Write to a full store, slowest (evicts down to 90%) | 26 ms | 214 ms | 71 ms |
| Eviction of 5,500 of 10,000 entries, with their files | 363 ms | 1,989 ms | 854 ms |
| Compaction of the index to 4,500 entries | 14 ms | 45 ms | 15 ms |
| `entries()` of 10,000 entries | 38 ms | 92 ms | 38 ms |
| `remove(url)` of a URL not stored, among 10,000 entries | 10 ms | 32 ms | 11 ms |
| `clearAuthorized()` with nothing authorized, among 10,000 entries | 5.3 ms | 6.1 ms | 5.2 ms |
| `count()` | under 0.01 ms | under 0.01 ms | under 0.01 ms |

With `InsecureTestCipher` from `testing.dart` (a cipher for tests in pure
Dart, slower than AES with hardware support), loading an encrypted index
of 10,000 entries took 112 ms on the Linux VM, 228 ms on the Galaxy A53 5G
and 101 ms on the iPhone SE (3rd generation); a hit read of a 500 KB body
7.4, 13 and 6.4 ms; a write of a new 50 KB entry 1.3, 2.8 and 1.6 ms. A
real cipher's cost depends on its implementation: measure it with the
benchmark.

### Pauses of the event loop

The cache does long work (loading the index, eviction, compaction,
`entries()`, `remove(url)`, `clearAuthorized()`) in slices that return to
the event loop every half millisecond to millisecond, so an app keeps
drawing frames meanwhile. An index larger than 1 MB is parsed in another
isolate, and this isolate only adopts the result.

The benchmark limits the slices of the cache's own work: their 99th
percentile over all the repetitions of an operation in a run (the longest,
when there are fewer than 100 slices) may take 2 ms on a desktop or server
and 8 ms on a phone. A slice timed with a stopwatch also contains any
garbage collection that ran inside it, which the percentile keeps from
deciding the result. `entries()` builds every entry in memory at once, so
garbage collection can land inside its slices: its slice time is listed
for reference, without a limit. The longest slice and the longest pause of
the event loop are shown for reference too: the pause also includes the
VM's garbage collection, which takes several milliseconds at a time on a
phone whatever the cache does, and, for an index parsed in another
isolate, starting that isolate.

| Slices: 99th percentile (longest pause, for reference) | Galaxy A53 5G | iPhone SE (3rd generation) |
| --- | ---: | ---: |
| Index load, 1,000 entries | 2.1 ms (1.3 ms) | 1.5 ms (1.2 ms) |
| Index load, 10,000 entries | 0.60 ms (13 ms) | under 0.1 ms (1.0 ms) |
| Index load, 50,000 entries | 0.11 ms (19 ms) | 0.36 ms (2.2 ms) |
| Index load, 10,000 entries, encrypted with the test cipher | 0.10 ms (13 ms) | under 0.1 ms (1.3 ms) |
| Eviction of 5,500 of 10,000 entries | 5.3 ms (6.6 ms) | 1.8 ms (1.4 ms) |
| Compaction of the index | 0.54 ms (3.0 ms) | 0.56 ms (1.4 ms) |
| `entries()` of 10,000 entries, for reference | 6.6 ms (7.6 ms) | 2.4 ms (2.3 ms) |
| `remove(url)` among 10,000 entries | 2.1 ms (2.0 ms) | 1.7 ms (1.7 ms) |
| `clearAuthorized()` among 10,000 entries | 0.51 ms (0.87 ms) | 0.50 ms (1.7 ms) |

The `entries()` figures include the garbage collection that copies its
10,000 `CacheEntry` objects, about once per repetition. A slice of the
eviction also counts the time it waits for the queue of file deletions
(when more than 64 files wait), so these figures are an upper bound of its
own work. On the Galaxy A53 5G, the longest pauses of the loads of an
index parsed in another isolate were 13 to 19 ms. On the Linux VM, the
99th percentiles of the slices of these operations were 1.8 ms or less
(`entries()`, for reference: 4.8 ms), except for `remove(url)`: 3.7 ms,
over its limit of 2 ms (0.99, 3.7 and 13 ms in the 3 runs). The longest
pauses there were 0.63 to 4.4 ms during the index load, 0.94 ms during the
compaction and 3.1 ms during the eviction, and 4.2, 1.8 and 0.74 ms during
`entries()`, `remove(url)` and `clearAuthorized()`.

To run them, see the
[benchmark README](https://github.com/metal-president/flutter_net/tree/main/packages/net_cache/benchmark).
CI runs them on every change to this package and warns when a result is
30% or more slower than on the previous run on `main`, or over its limit.

## Native HTTP clients

NSURLSession and Cronet have their own HTTP caches. Left on, they answer
from their cache, turn 304 into 200, and make the metadata wrong (caching
still works). [`net_http`](https://pub.dev/packages/net_http) returns these clients with their
cache turned off:

<!-- no-check -->
```dart
final cache = NetCache(client: nativeHttpClient());
```

To configure the clients yourself: for `cupertino_http`, set
`URLSessionConfiguration.cache` to null; for `cronet_http`, build the
`CronetEngine` with `cacheMode: CacheMode.disabled`.

## Other HTTP clients

The cache sends its requests with a `package:http` client, so a client of
another HTTP library works in one of two ways. The examples use
`OtherClient`, `OtherRequest` and `OtherResponse` for that library's types.

**1. As the client of the cache.** Wrap the other client in an
`http.BaseClient`. Everything the cache does (freshness, revalidation,
retries, offline use) then works with it:

<!-- no-check -->
```dart
class OtherClientAdapter extends http.BaseClient {
  OtherClientAdapter(this._client);

  final OtherClient _client;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final OtherResponse response;
    try {
      response = await _client.fetch(
        OtherRequest(
          request.method,
          request.url,
          headers: request.headers,
          body: await request.finalize().toBytes(),
          // So that cancelled requests and timeouts stop the other client.
          cancel: request is http.Abortable ? request.abortTrigger : null,
        ),
      );
    } on OtherCancelledError {
      throw http.RequestAbortedException(request.url);
    } on OtherNetworkError catch (error) {
      throw http.ClientException(error.message, request.url);
    }
    return http.StreamedResponse(
      // A Stream<List<int>>, with its errors converted too. Each chunk must
      // be a list of its own: the cache passes it on and stores it later.
      response.body.handleError((Object error) {
        if (error is OtherCancelledError) {
          throw http.RequestAbortedException(request.url);
        }
        throw http.ClientException('$error', request.url);
      }),
      response.statusCode,
      contentLength: response.contentLength,
      reasonPhrase: response.reasonPhrase,
      request: request,
      // Lowercase names; several values of one header joined with ", ".
      headers: {
        for (final MapEntry(:key, :value) in response.headers.entries)
          key.toLowerCase(): value.join(', '),
      },
    );
  }

  @override
  void close() => _client.close();
}

final cache = NetCache(client: OtherClientAdapter(OtherClient()));
```

- Pass every request header to the other client and every response header
  back, including `ETag`, `Last-Modified`, `Cache-Control`, `Date`, `Age`
  and `Vary`.
- Turn off the other client's own HTTP cache, if it has one, as with the
  [native clients](#native-http-clients): it would answer instead of the
  server and turn 304 into 200.
- Network failures become `http.ClientException` (any other `Exception`
  is treated as one too), and a cancelled request
  `http.RequestAbortedException`, both when the request is sent and while
  the body is read.
- This adapter reads the request body into memory before sending it. If
  the other library takes a stream as the body, pass
  `request.finalize()` instead for large uploads.
- The tests of this package run the HTTP caching tests through an adapter
  like this one.

**2. Inside the other client.** If the other library has adapters or
interceptors that can answer a request themselves, answer from a
`CachingClient`:

<!-- no-check -->
```dart
final caching = CachingClient(cache: NetCache());

Future<OtherResponse> answerFromCache(OtherRequest request) async {
  final cacheRequest = http.AbortableRequest(
    request.method,
    request.url,
    // So that a request cancelled in the other library stops the cache.
    abortTrigger: request.cancel,
  )..headers.addAll(request.headers);
  if (request.body case final body?) cacheRequest.bodyBytes = body;
  final response = await caching.send(cacheRequest);
  return OtherResponse(
    response.statusCode,
    headers: response.headers,
    body: response.stream,
    contentLength: response.contentLength,
    reasonPhrase: response.reasonPhrase,
  );
}
```

The cache then sends its requests with its own client (or the `inner`
client of the `CachingClient`), not with the other library, and
interceptors that run after this one do not see them.

## Testing

`package:net_cache/testing.dart` has a controllable clock, a fake network,
a conformance check for custom stores, and `InsecureTestCipher`, a
`StoreCipher` for tests of an encrypting `DiskStore` (it hides and checks
the data but is not secure):

```dart
final clock = FakeClock(DateTime.utc(2026));
final network = FakeNetwork()
  ..on('https://example.com/a', (request) => FakeResponse(200,
      body: 'hello', headers: {'cache-control': 'max-age=60'}));
final cache = NetCache(client: network, clock: clock.now);

await cache.get(Uri.parse('https://example.com/a'));
clock.advance(const Duration(minutes: 2));
network.offline = true;
final response = await cache.get(Uri.parse('https://example.com/a'));
assert(response.cacheInfo.source == CacheSource.staleIfError);
assert(network.count() == 2); // The request that failed counts too.

// A response is stored after its body ended: flush before checking the
// store, its changes or the log.
await cache.flush();

// A custom store conforms when the report has no failures. Pass `reopen`
// to also check that a persistent store keeps its entries.
final report = await checkStoreConformance(MemoryStore.new);
print(report); // Each failure with the expected and actual result.
assert(report.failures.isEmpty);
```

In a widget test, whose clock is fake, a cache over a `MemoryStore`
works with the pumps of the test alone, wherever it was made: in the
test, in `setUp`, or once for several tests (in a browser, compiled to
JavaScript, `put` and `putStream` need real time all the same). A
`DiskStore` works on real
files: use a cache over one within `tester.runAsync`.

A body that arrives as from a network, in parts (of 64 KB at most as a
rule), is stored as it arrives, with no timer. `FakeNetwork` sends a
body given as a string or a list that way, so tests with it, and with
`FakeNetImage` of `net_image`, need nothing more for that.

When 512 KB or more of a body wait to be written at once (a large body
that a fake client of yours, such as `MockClient` of `package:http`,
sends in one chunk), they are written and digested in slices, which
return to the event loop on timers of zero duration. So does the work of
the cache that goes through its entries (such as `clearAuthorized`,
`remove` of a URL, `removeWhere`, `trim` and `entries`), each time a
slice of it has lasted half a millisecond: as a rule with many entries,
and now and then with a few, when the machine is slow at that moment. A
test with a fake clock (a widget test, `package:fake_async`) runs no
timer until it lets time pass. The response still ends (unless more than
16 MB wait to be written besides its last chunk, which pauses the
download). But the next requests for it, the methods of the cache and
`close` (whose time limit is a timer too) wait for those timers, and a
widget test that ends before they ran fails with `A Timer is still
pending even after the widget tree was disposed.` Such a test does one of
two things. It makes the caches work without timers:

<!-- no-check -->
```dart
setUp(runCacheWorkWithoutTimers);
tearDown(runCacheWorkWithTimers);
```

The same is stored and reported, in the same order, with no timer (for
tests only: an app would hold up its frames). Or it runs the timers once
the response is read:

<!-- no-check -->
```dart
await tester.pump(Duration.zero); // Or: await tester.pumpAndSettle();
// With package:fake_async: async.elapse(Duration.zero);
```

One call is enough, whatever the size of the body, and it comes before
the test awaits something that waits for the body to be stored: a test
that awaits one of those first (`await cache.count()`, a second request)
does not go on, and fails only at its timeout. A `prefetch` of such a
body ends only once the timers ran: start it, pump, then await it. The
same goes for a call that goes through the entries: start it, call
`pump(Duration.zero)`, then await it.

## Custom stores

A store extends `CacheStore` (it is an abstract class, so new methods can
come with a default implementation). `readHeaders`, `openReadRange`,
`entryCount` and `evictionCandidates` have defaults built on the other
methods. Override them when the store can do better: `openReadRange` reads
the body from the start by default, so a store that can seek should
override it, and `evictionCandidates` sorts every entry by default, so a
store with many entries should keep them in eviction order and return true
from `keepsEvictionOrder`.
`openRead` and `openReadRange` set `StoredResponse.replacedBy` when the
entry was stored again since it was read, so that the cache serves the
body with the headers it belongs to.
`checkStoreConformance` checks all of them, including the eviction order.
A writer gets the bytes that the readers of the response have: it must not
change them, and copies them to keep them once the body ended.

The methods for the partial bodies of interrupted downloads
(`keepsPartialBodies`, `keepPartial`, `partialBody`, `partialBodies`,
`openReadPartial`, `openWriteAfterPartial` and `removePartial`) need no
implementation: the cache keeps no partial body, and asks a store that
returns true from `keepsPartialBodies` for those that it still holds only
to remove them. `checkStoreConformance` checks them for such a store.

<!-- no-check -->
```dart
final class MyStore extends CacheStore {
  // variants, get, entries, openRead, openWrite, update, touch, remove,
  // clear, totalBytes, flush, close, maxBytes, maxEntries, maxUnusedAge.
}
```

`clearAuthorized` does not throw when the store fails to list or to
remove an entry: `onError` gets one `NetCacheStoreException` whose
`incompleteClear` is set, and the call returns the number of entries
that it removed (not those that the store could not remove), with the
responses of authorized requests that were read and are not stored yet.
While the app runs, the cache does not return an entry whose removal
failed, and asks the store to remove it again at the next `flush`,
`clearAuthorized`, `clear` and `close`; a store of your own that still
keeps it when the app ends returns it again at the next start. Treat an
error that `onError` gets during a sign-out as a sign-out that is not
done: call `clearAuthorized` again, or `clear`, which throws when the
store fails.

A store that wraps another one passes on `beforeClear`, `clearsDone` and
`clearedElsewhere`, and, when the store behind it is a `CloseAwareStore`
(a `DiskStore` is one), implements `CloseAwareStore` and passes on its
`closeStarted` (without it, a `DiskStore` of the same isolate that opens
the directory of a `DiskStore` behind it waits only from the `close` of
that store, and finds the directory held while the cache ends its own work
before it). Without `beforeClear`, a `DiskStore` behind it marks no
sign-out (the next start does not remove it again) and tries no file of a
partial body again that it could not delete when it opened, and an
`IndexedDbStore` neither reads its index again nor tells the other tabs; see
[A sign-out while the store works in memory](#a-sign-out-while-the-store-works-in-memory).

`CacheEntry.digest` is a 64-bit hash of the body (computed by `NetCache`
as the body arrives), as 16 lower-case hex digits, the same in every store
and on every platform (the VM, JavaScript and WebAssembly give the same
values). It is used for two things only: to tell whether a body that is
stored again is the same as before (a `notModified` change instead of
`updated`), and to tell versions of a body apart. It is not a
cryptographic hash, and nothing checks a body against it: it uses no
secret key (it starts from fixed, public constants), so someone who
chooses the bodies can make two with the same value, while two different
bodies that were not made for it have the same value with a chance of
about 1 in 2^64. It uses the HalfSipHash round function with fixed, public
constants as its key (one round per 32-bit word of the body, three
finalization rounds for each half of the result) and also mixes in the
length of the body, so its values are not HalfSipHash values. HalfSipHash
is the variant of SipHash with 32-bit words, defined at
[github.com/veorq/SipHash](https://github.com/veorq/SipHash); SipHash is
described in Jean-Philippe Aumasson and Daniel J. Bernstein,
[SipHash: a fast short-input PRF](https://eprint.iacr.org/2012/351)
(2012). The implementation here is the package's own. Hashing 5 MB in
pieces of 64 KB took 4 to 6 ms compiled ahead of time, depending on the
code that calls it, on a Mac with an Apple M3, and in Chrome on the same
machine 2.6 to 2.7 ms compiled to JavaScript and 6.5 to 7.0 ms compiled
to WebAssembly.

## Maintenance

The package supports the Flutter versions listed under Requirements and is
tested on stable and beta. Changes are listed in the
[changelog](CHANGELOG.md); versions follow semantic versioning.

## License

MIT
