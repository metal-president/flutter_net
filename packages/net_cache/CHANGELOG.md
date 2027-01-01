## 0.2.3

This version fixes problems in `NetCacheProxy` and in how a `Range` header is
read: move to this version.

- `NetCacheProxy` gives the connection of a `HEAD` request back once it is
  answered.
- The value of a `Range` header is read in another way. Which values are valid,
  and the range that each stands for, stay the same.

## 0.2.2

This version fixes cases in which a removal left something behind: move to
this version.

### Signing out ends the requests that wait

- A request that only reads and was made before `clearAuthorized`, `clear` or a
  `removeWhere` with `forSignOut` ends with a `NetCacheCancelledException` when
  it still waits at the call, whether it is an authorized one or not: also one
  for a public file. Make it again: it gets its response.
- **On a server** (a cache with `shared: true`), `clear` now ends the
  authorized requests that wait at the call in the same way: catch the
  exception, or make them again. To free room only, call
  `removeWhere((_) => true)` in place of `clear`: the requests in progress
  go on.
- So an image of `net_image` that is loading at a sign-out, also at one in
  another tab, can show its error. An app that stays on the same screen waits
  for `NetImage.clearAuthorized()` (or `NetImage.clearAll()`), and then gives the
  screen another `key`: every image on it loads again.

  ```dart
  // The images are below a KeyedSubtree(key: _images, child: ...).
  await NetImage.clearAuthorized();
  if (!mounted) return;
  setState(() => _images = UniqueKey());
  ```

  `NetImage.retryAll()` in place of the new key loads only the images again that
  show their error by then: one that waited for a connection or a retry gets its
  error when its turn comes, which can be 30 seconds or more after the call.
- A large body that was requested before the call can end so too when the app,
  or a player, stops reading it for 2 seconds or more, before the call or after
  it, and then reads on, also that of a public file or video: the cache can have
  given up its connection, and no longer asks for the rest. Request it again.
- What a request can wait for: the store, its `headersBuilder` or `resolveUrl`,
  a connection, a retry, the body of another request for the same response, the
  server that confirms its stored response (also when that answers with an error
  such as a 503), or, for a `getFile`, the store that writes its body.
  `prefetch` returns false then, and a `NetCacheProxy` answers with a 502. An
  app that does not wait for the call ends a request that it made right before
  it: `cache.get(url)`, then `cache.clearAuthorized()`.
- What goes on: what the server itself answers to a request that was sent
  before the call and waits for none of these, a request that writes at the
  server (such as a `PUT`), every request in a `shared` cache but an authorized
  one, and a request made after the call, whether the app waits for the call or
  not, but for these two.
- Wait for `NetImage.clearAuthorized()` and `NetImage.clearAll()` before the
  authorized requests of the next user start:

  ```dart
  await NetImage.clearAuthorized();
  // Then the requests of the next user:
  final profile = await cache.get(profileUrl, headers: headersOfNextUser);
  ```

  Such a call signs out in steps, and each step ends the authorized requests
  that wait by then, also one made since the call. When one ends so, make it
  again. A public request can end so too, when an image is first loaded through
  its cache while the call runs.
- On the web, an authorized request made in the 2 seconds after a sign-out in
  another tab, or of another `NetCache` of the page on the same database, can
  end in the same way. So can any request made before this tab learnt of that
  sign-out (while it opens, for example), or later, when that tab takes longer
  for it: make it again.
- For a button that empties the cache, use `removeWhere((_) => true)` in place
  of `clear`: the requests in progress go on. Call a `getFile` again that ends
  with a `NetCacheStoreException` then: its body was removed before its file was
  ready.

### Changes

- Interrupted downloads start from the beginning in this version.
  `ResumeOptions` stays, and has no effect: the cache keeps no part of a
  download, and the parts that an earlier version kept are deleted.
- `clearAuthorized` and `removeWhere` can also remove a response that is
  stored while they run: the next request downloads it again, and one that
  `put` stored has to be put again.
- After a `clearAuthorized`, a `clear`, or a `removeWhere` with
  `forSignOut`, a request goes to the server also while one for the same
  response that was made before is in progress, and the response of an
  authorized one that was in progress is not stored (with `forSignOut`:
  when the call is for it). A `shared` cache marks no response, and stores
  such a one as before.
- In a `shared` cache, `clearAuthorized` still removes nothing, but there too,
  a request made after it goes to the server while one that was made before is
  in progress, an authorized request that waits ends with a
  `NetCacheCancelledException`, as at a `clear`, and `updates` get a `cleared`
  change. (A `getFile` whose body is arriving still returns its file.) On the
  web, the other tabs learn of the call too.
- A request for which `isAuthorized` told true once stays an authorized
  request, also when `isAuthorized` tells otherwise by the time its
  response arrives. A request for which it throws is an authorized one: the
  type of the error goes to the log, and the error no longer to the caller.
- `isAuthorized` is asked more often: when the request is made (also for one
  that is answered from the store), when its headers are built, and when its
  response arrives; each time with the names of the headers as they were
  given, and, while it does not tell true, in lower case (`x-api-key`) and
  with capitals (`X-Api-Key`). Compare the names with `containsKey` or
  `toLowerCase()`.
- It is also asked with the headers of the request that the response names
  (`response.request`), to which an HTTP client can add credentials (a
  `RetryClient` that signs in again after a 401, for example). So a response
  that was stored can now be marked for `clearAuthorized`, or not be stored
  at all, also without an `isAuthorized` of your own: with
  `AuthorizedStorage.none`, and in a `shared` cache without `public`,
  `s-maxage` or `must-revalidate`. To store it, use
  `AuthorizedStorage.memoryOnly` (it is then kept in memory alone, and no
  longer there at the next start of the app) or `store` (`clearAuthorized`
  then removes it), or let the server of a `shared` cache send one of these.
  When these credentials are those of the app, the same for every user, pass
  an `isAuthorized` that tells false for them.
- A response in a `DiskStore` that the server confirms with a 304 keeps its own
  headers.
- A response whose stored headers cannot be read when the server confirms it
  with a 304 is no longer stored again without them.
- The README lists what an app does at a sign-out. When the HTTP client or the
  browser adds the credentials (cookies, for example), it says to keep what
  differs by user out of the cache. It also says to sign out once more when the
  app starts and no user is signed in; what to do when another user signs in
  without a sign-out before, when a sign-out fails, and in the other tabs on the
  web; and shows a `cacheKey` for each user: see Signing out.
- The README and the API documentation say for which requests `headersBuilder`
  is called: a `GET`, and a `POST` with `cachePost`.

## 0.2.1

This version fixes more cases in which what a user who had signed out
(`clearAuthorized`, `clear`) left was returned again, also at the next
start of the app: see Fixes. Most of them are in 0.2.0 and 0.1.0 too:
move to this version (see "Moving from 0.2.0").

### Moving from 0.2.0

- A store written with `implements CacheStore` no longer compiles: this
  version adds `beforeClear`, `clearsDone` and `clearedElsewhere` to
  `CacheStore`, each with a default implementation for a store that
  extends it. Extend `CacheStore`, as the README asks since 0.2.0, or add
  the three (see New).
- A store of your own that wraps another store has to pass the three on
  to it, and one that wraps a `DiskStore` should implement
  `CloseAwareStore` too (see New).
- A subclass of `NetCache` that overrides `put`, `putStream` or
  `removeWhere` has to add their new parameter (`authorized` for the first
  two, `forSignOut` for `removeWhere`; see New).

### Fixes

- A `DiskStore` that could not open its directory (it works in memory
  since it opened, or, without `fallbackToMemory`, its operations throw)
  now deletes what earlier runs stored there at `clearAuthorized` and
  `clear` of the cache, when it can take the directory at that moment: the
  responses of the user who signed out, and every other response there.
  When it cannot (also when there is no directory at its path then, as on
  storage that is not mounted, which can bring it back), that does not
  make the call throw: the cache's `onError` gets a
  `NetCacheStoreException` with `incompleteClear`, and the store tries
  again at the next of these calls and when it closes. An `IndexedDbStore`
  that could not open its database empties it in the same way. Before,
  those responses were found by the next run that could use the directory
  or the database.
- A `DiskStore` that left its directory while it ran tries again, at those
  calls, at `flush` and when it closes, to delete the files of its own
  that it could not delete when it left (with `incompleteClear` at those
  calls while some are left, and at the close after such a call that could
  not delete them all; a `flush` tells nothing, and logs one warning with
  their number).
- A `clear` of a `DiskStore` that cannot lock its directory again (it then
  works in memory, and deletes the files that it wrote there) throws once
  those deletes ended, and says whether they all worked (a file that a
  read or a write still uses goes when that ends, and is counted apart):
  when some files could not be deleted, its error has `incompleteClear`
  (all) and their number, and the store tries again as above. Before, it
  threw at once, saying that the files were deleted, also when some were
  not.
- When the store cannot remove some of the responses of authorized
  requests at `clearAuthorized` (a store of your own whose `remove`
  throws, or an `IndexedDbStore` whose database refuses), or the parts
  of their interrupted downloads, or cannot list them, those responses
  are no longer returned, and those parts no longer continued, while the
  app runs. Their removal is tried again at the next `flush`,
  `clearAuthorized`, `clear` and `close`, and `onError` gets one
  `NetCacheStoreException` with `incompleteClear` and their number. When
  more than 1,000 cannot be removed, or they cannot be listed, no stored
  response of an authorized request is returned until a removal of all
  of them worked (after more than 1,000, until a `clear` worked). A
  `clear` whose store cannot be emptied keeps them in the same way, and
  its caller gets the failure (`onError` gets it as well, once: see
  Behaviour changes).
  Before, a request of the next user for the same URL could get such a
  response.
- A request made while `clearAuthorized` or `clear` removed the stored
  responses (from the call until that removal ended) could be answered
  from them: the next user could get a response of the user who signed
  out. Such a request now waits for that removal before it reads the
  store, for `responseTimeout` + `idleTimeout` at most; after that time,
  it reads nothing of the store (neither a stored response nor the part of
  an interrupted download) and goes to the network. `peek` and `contains`
  wait in the same way, and find nothing after that time; `entries` and
  `storedHeaders` too (since 0.1.0, they gave the URLs and the stored
  headers of the entries of the user who signed out during the call).
- A sign-out with an `IndexedDbStore` reaches the other tabs of the site
  that use its database. `clearAuthorized` reads the index of the
  database again before it removes, so that it also removes what the
  other tabs stored since this tab read the index (tabs that have closed
  since too). And when it starts, the store tells the other open tabs
  (with a `BroadcastChannel`): each signs out as well, so that it no
  longer returns what it holds in memory of the user who signed out, and
  its `updates` get a `cleared` change. At a `clear`, the other tabs
  forget their copies of the index and what they hold in memory; what a
  tab then cannot remove of what it still lists is not returned in that
  tab, and its removal is tried again at its next `flush`, sign-out and
  `close`. Before,
  `clearAuthorized` removed only what this tab's copy of the index knew,
  and another tab that stayed open answered from what it held in memory
  until it signed out itself or was loaded again.
- `close` waits for the `remove` and `removeWhere` calls in progress
  before it closes the store, for its 5 seconds at most, also for those
  called right before it in the same turn and not waited for (an app
  that reads a response at a sign-out, for example a 401, and then
  removes and closes without waiting): what they remove is removed, and
  the store writes it when it closes. Before, `removeWhere` failed with
  a `StateError` and removed nothing; so did `remove` while the body of a
  response that was read was not stored yet (right after any response
  was read), and otherwise it could leave some of the responses of its
  URL. One that has not ended after those 5 seconds stops, and returns
  what it removed, with a warning in the log.
- Removals at the same time count each entry once: two `remove` calls
  for a URL, two `removeWhere` calls, or one of them and
  `clearAuthorized`, `trim` or the eviction that a write starts; `updates`
  gets the change of that entry from the one that counts it (`evicted`
  from `trim` and eviction). `remove` and `removeWhere` no longer count an entry
  that the store could not remove, and send no change for a URL of which
  they removed nothing. Before, both could count it, and a removal that
  the store refused counted too.
- An `IndexedDbStore` whose database refuses the removal of an entry
  (also one that it removes to make room) keeps the entry, and throws.
  Before, it no longer listed the entry while the database still had it,
  so that later removals left it there for the next page load.
- The deletion, in the background, of the files that no entry of a
  `DiskStore` names (left by a crash or a failed delete), which starts
  when the store opens, stops at a `clear` of the cache or of the store.
  Before, it went on in the directories that the clear had emptied, and
  `onError` got a `PathNotFoundException` when it found one of them
  gone.
- A `DiskStore` that another store took the directory from (and that
  falls back to memory) deletes the headers file that an update wrote
  as it fell back, also when the delete that the fallback started for
  that file found none and returned after the update. Before, that file
  could be left in the directory of the other store.
- The values of the request headers that a response names in `Vary` (with
  `Vary: Authorization` or `Vary: Cookie`, the credential itself) are no
  longer kept: an entry keeps the SHA-256 hash of each, in the memory
  layer and in every store. Before, a `DiskStore` without a `cipher`
  wrote them to its index file as they were, and they stayed there after
  the entry was removed (by `clearAuthorized` too) until the index was
  written anew; an `IndexedDbStore` kept them in its records.
- A `DiskStore` syncs its index file to the device at `flush`, at
  `close` and at a sign-out (`clearAuthorized` and `clear` of the
  cache), and a new index file before it takes the place of the index,
  so that a sign-out stays after a power loss or a crash of the
  operating system (the README says where it may not: macOS and iOS,
  and an index file written anew shortly before). Before, the index
  file was never synced. The flushes that the store starts by itself
  after a change do not sync, and bodies are not synced.
- A sign-out with a `DiskStore` that cannot delete the files of the
  part of an interrupted download that it removes (of an authorized
  request) is told: `clearAuthorized` gives `onError` an
  `incompleteClear`, and tries again at the next `flush`, sign-out and
  `close`, as for the stores that cannot remove a response; a `clear`
  gives the `onError` of the store an `incompleteClear`. Before,
  `clearAuthorized` told nothing, and a `clear` gave the `onError` of
  the store an error without `incompleteClear`; the next start of the
  app could continue that download, for the next user too.
- A sign-out with a `DiskStore` that cannot delete the body files of the
  responses that it removes is told: `clearAuthorized` gives `onError`
  one `incompleteClear`, with their number (when the sign-out left
  something else too, the report of that alone: the next start deletes
  those files with the rest), and a `clear` gives the `onError` of the
  store an `incompleteClear`. No entry names those
  files, so none of them is returned; the store tries again to delete
  them when the app calls `flush` and when it closes, and deletes them
  when it opens next. The count that `clearAuthorized` returns is that
  of the responses it removed, as before. Before, `clearAuthorized` told
  nothing, and a `clear` gave the `onError` of the store an error
  without `incompleteClear`.
- A `DiskStore` deletes again, at `clearAuthorized` and `clear` of the
  cache, the files of the parts of interrupted downloads that it removed
  before (with `remove`, a `clear`, a response that took the place of a
  part, or to make room) and could not delete then, of any request; while
  some are left, the cache's `onError` gets an `incompleteClear`, and the
  store tries again at the next of these calls and when it closes.
  Before, such a sign-out told nothing, and the next start of the app
  could continue that download, for the next user too.
- A sign-out with a `DiskStore` whose removal is not written when the
  app ends (the store could not write its index, or delete the files of
  a part that it removed) is done again at the next start: the store
  writes a file named `pending-clear` in its directory before the
  removal, with its scope, and deletes it once the removal is written
  and synced. A start that finds it removes that scope again (the
  responses of authorized requests, or all of them after a `clear`)
  before the store returns anything. When the file cannot be written,
  `onError` gets an `incompleteClear`, and the call removes all the
  same. Before, the next start could find those responses (and continue
  those parts), for the next user too. Right after a power loss, the
  file may be gone (see Signing out in the README).
- Two responses for one URL that arrived in the same millisecond with
  the same body, one of an authorized request and one without
  credentials (or those of two users), are no longer taken for one
  version: a cache gives each response that it stores, and each `put`, a
  time of storing (`CacheInfo.storedAt`) that it gave no other one, in
  whole milliseconds (a millisecond after the one before when several
  arrive in the same millisecond, or while the clock stands still or
  goes back). Before, a request that started after `clearAuthorized`
  could get the response of the user who signed out: through the 304 of
  a revalidation that had started before the call, or through a body
  that the cache kept in memory for the other response; and with a
  `DiskStore`, a 304 for the response without credentials could mark the
  authorized one as one without credentials, which `clearAuthorized`
  then left, also for the next start. Since 0.1.0.
- A 304 for a response without credentials, which a request had read
  before a 304 of an authorized request marked it, no longer takes the
  mark off. Before, `clearAuthorized` then left the response, and with a
  `DiskStore` the headers of the authorized 304 with it, for the next
  user and the next start. Since 0.1.0.
- A `flush` of a `DiskStore` that waited for another flush whose write
  of the index failed (whoever had started it) writes the index anew
  before it returns, or throws when it cannot. Like `close`, it also
  flushes once more when something reached the store while it wrote.
  Before, it returned without the index written and without the
  failure: a `clearAuthorized` whose write waited so returned without
  telling it, and an app killed before the store tried again by itself
  found what was removed listed by `entries()` at its next start (none
  of it was returned, and after a sign-out the file `pending-clear` had
  that start remove it again).
- While a `DiskStore` cannot write its index anew (after a full disk,
  for example), a flush that the store started by itself before an
  attempt failed leaves the next attempt to the interval after that
  failure. Before, it made one more attempt at once, which writes the
  whole index, and the interval doubled once more.
- `clearAuthorized` deletes the files that `getFile` returned for
  authorized requests (temporary files, and stored files that it
  protects), and `clear` every file that it returned. A `getFile` of an
  authorized request in progress at one of them throws
  `NetCacheCancelledException`, and what it wrote is deleted before the
  call returns. A file that cannot be deleted gives `onError` an
  `incompleteClear`, and deleting it is tried again at the next `flush`,
  `clearAuthorized`, `clear` and `close`. Before, those files stayed:
  a temporary file until `release()`, until a later `getFile` deleted it
  after `temporaryFileLifetime` (24 hours by default), or until a
  `DiskStore` opened again, and a stored file until `release()` or the
  end of `protectFor`; and a `getFile` in progress downloaded the body again
  after the call, with the headers of the user who signed out. Since
  0.1.0.
- A sign-out (`clearAuthorized` or `clear`; of a shared cache, `clear`
  alone) gives each `NetCacheProxy` of the cache a new token: from the
  call on, it refuses with 403 the URLs that it made before, also those
  made without headers, and `urlFor` makes them with the new token.
  Before, the token stayed for the life of the proxy: whoever had an
  earlier URL (the player of the user who signed out, or an app that saw
  it) could still ask the proxy for any path of the origins registered
  without headers, and get what the cache returns for it. Since 0.1.0.
  The proxy also forgets then the lengths of the bodies that it served:
  a range that the next user asked for at the same URL, up to the length
  of the body of the user who signed out, was taken for the whole body,
  and answered with the whole body of the next user. Since 0.1.0.
- A `DiskStore` that discarded its index when it opened (one that is not
  valid, for example) and could not delete the files of the parts of
  interrupted downloads took those parts on, although it tried again to
  delete their files at the next `flush` or `close`: a download continued
  from one could fail. It no longer takes them on.
- A second `close` of a `NetCache` or a `DiskStore` returned at once while
  the first one was still closing the store: an app that waited for it,
  and then opened the same directory (after another part of the app
  closed the cache without waiting, for example), found the directory
  still held, and the new store worked in memory or threw. A later call
  now returns when the first one does, once the directory is released (see
  Behaviour changes). Since 0.1.0. A `DiskStore` that opens a directory, or
  deletes what earlier runs stored there (at a clear, when it could not open
  it), while a store of the same isolate that took the directory is
  closing it (from the start of the `close` of its `NetCache`, which
  closes the store once its own work ended; also a `DiskStore` closed
  while it still opens, and one that waited with it, took the directory
  first, and is closing: each is waited for), also waits until that close
  released it, 10 seconds at most in all (then it fails as before, as for
  a store that keeps it open): before, it found the directory held at
  once, also right after another part of the app started the close without
  waiting.
- On platforms other than Windows, a `DiskStore.close` called while a
  `clear` that was not waited for moved the store to memory (it could not
  lock the directory again) could return while the store still had its
  lock file open there, or its index file while a write to it was in
  progress. It now returns once the store closed both. Since 0.2.0.
- The file of a response removed while a read used it (by a sign-out,
  for example: a stored body, or the part of an earlier download that a
  request continued) could stay after a `DiskStore.close` until the store
  was opened next, when the read's stream had been cancelled (by the app,
  or by the cache as it closed) and the read had not closed the file yet:
  on Windows, where closing a file takes longer. After a `flush` or a
  `clear`, it went a moment later. `flush`, `clear` and `close` now wait
  for such reads to close their files, 1 second at most (see Behaviour
  changes): the file is gone when they return. Past that, a warning goes
  to the log; after a `flush` or a `clear`, the file goes when the read
  ends; as the store closes, it is deleted all the same on platforms
  other than Windows (unless something else still uses it), and stays
  until the store is opened next on Windows. Since 0.1.0.
- A read of a body (stored, or the part of an earlier download) whose
  stream was cancelled while it waited for a file slot of a `DiskStore`
  (all `maxOpenFiles` in use) kept its file until it had a slot: a
  sign-out, a removal or a `clear` meanwhile left that file, which went
  once a slot was free, or when the store was opened next. The read now
  gives the file back at the cancel, also under the memory layer of the
  cache, which passed a cancel on when the next chunk came (for bodies of
  up to an eighth of `memoryMaxBytes`). The read of an encrypted body hears
  of the cancel once it has bytes: its file still goes once it has a
  slot, and `flush`, `clear` and `close` do not wait for it. Since 0.1.0.
- A `DiskStore` whose `clear` could not empty its directories (a file in
  use, as on Windows) left their files there until it was opened next,
  for the files of authorized responses too: it now tries again to delete
  them at each `flush`, at a sign-out and as it closes, as it does with
  the files that it deletes one by one. Since 0.1.0.
- A `DiskStore` whose path led to another directory while it was open (a
  link on the way that leads elsewhere, or a change of the current
  directory when the path is relative) went on in that one: its clears
  left what it had stored in the directory that it opened, where a later
  store found it. It now keeps its files, and those of
  `transientDirectory`, in the directory that it resolved when it opened
  (`resolvedPath`), and the paths that `getFile` returns start with that
  path once it opened. When that path has U+FFFD, which Windows gives in
  place of a name that it cannot read, the store uses its path as before
  (see `DiskStore.directory`). Since 0.1.0.

### New

- `CacheStore.beforeClear`, which the cache calls at the start of
  `clearAuthorized`, `clear` and a `removeWhere` with `forSignOut` (with
  `CacheClearScope.all`), before it removes entries. It does nothing by
  default. A store of your own that wraps another store has to pass it
  on (see "A sign-out while the store works in memory" in the README).
  A store written with `implements CacheStore` (instead of `extends`, as
  the class asks) has to add it.
- `CacheStore.clearsDone`, which the cache calls once the removals of
  its `clearAuthorized` and `clear` calls, and of its `removeWhere` calls
  with `forSignOut`, are written and none of them left anything: a
  `DiskStore` deletes its file `pending-clear` then. It does nothing by
  default. A store of your own that wraps another store has to pass it
  on, as it does `beforeClear`: else that file stays until the next
  start, which removes that scope again. A store written with
  `implements CacheStore` has to add it.
- `CacheStore.clearedElsewhere`: the sign-outs and clears that another
  store of the same storage tells (an `IndexedDbStore` in another tab of
  the site), at which the cache signs out as well. Empty by default. A
  store of your own that wraps another store has to pass it on, as it
  does `beforeClear`. A store written with `implements CacheStore` has to
  add it.
- `CloseAwareStore`, a type apart from `CacheStore` with one method,
  `closeStarted`, which the cache calls on a store that is one when its
  `close` starts, before it ends its own work and closes the store: a
  `DiskStore` is one, and notes then that it is closing, so that another
  `DiskStore` of the same isolate that opens the directory meanwhile waits
  for its close (see Fixes). A store of your own that wraps a store that is
  one implements it too and passes the call on: else another `DiskStore`
  that opens the directory meanwhile waits only from the `close` of the
  store behind it, and finds the directory held before that. A store that
  implements `CacheStore` has nothing to add for it.
- `DiskStore.resolvedPath`: the path of the directory as the store
  resolved it when it opened (links, `.` and `..` resolved), or null
  before that and when it could not make or resolve the directory. It does
  not change afterwards, also when a link on the way leads elsewhere
  later: the store keeps its files there, unless it has U+FFFD (see
  Fixes). `NetImage` compares it with the directory of a new default
  cache.
- `NetCacheStoreException.incompleteClear` (and the constructor of the
  same name): set on the error of a `clearAuthorized`, a `clear` or a
  `removeWhere` with `forSignOut` that could not remove everything it
  removes.
- `put` and `putStream` take `authorized`: with `true`, the entry is
  stored as the response of an authorized request, so that
  `clearAuthorized` removes it, and `storeAuthorizedResponses` applies
  to it (with `AuthorizedStorage.memoryOnly` it is kept in memory only;
  with `AuthorizedStorage.none`, and in a shared cache, it is not stored,
  and the `CacheInfo` returned says so with `NotStoredReason.authorized`).
  A subclass of `NetCache` that overrides `put` or `putStream` has to add
  the parameter.
- `NetCache.open()`, which starts opening the store before the first
  request (a `DiskStore` reads its index then), so that the first request
  waits less for it, or not at all once it is done. Without it, the store
  opens at the first call that uses it, as before.
- `removeWhere` takes `forSignOut`: the removal is part of a sign-out,
  that of what a layer over the cache stored itself for the user who signs
  out (`NetImage.clearAuthorized` removes so what `NetImage.put` stored).
  The cache has a `DiskStore` mark a removal of all before it (the file
  `pending-clear`), and the removal is written before the call returns. A
  `put` called before the call stores nothing that the test matches, also
  when it ends after the call returned or after a `clear` (its `CacheInfo`
  says `NotStoredReason.authorized`); a request that began before the call
  is removed when its response is stored while the call removes, not when
  it is stored later (while the call writes the store at its end, or after
  it returned). When it cannot end (a `close` that does not wait longer
  for it), or the store cannot list, read or remove the entries, `onError`
  gets one `incompleteClear` with `CacheClearScope.all`, and the mark
  stays until a `clear` works: the next start empties the store. When a
  `DiskStore` cannot delete the files of an entry that the call removed
  (marked authorized or not), `onError` gets one `incompleteClear` with
  `CacheClearScope.all` at its end (unless a sign-out before it left
  something, or another one runs: the mark then stays), and the next start
  deletes them. What the test matches is not returned while the call runs
  (but for such a response of a request, stored while the call writes the
  store at its end), nor after it when it left something (on the web: in
  this tab), unless the cache stored in its place a response whose request
  or `put` began after the call started (such as that of the next user;
  one stored under the id of an entry that the call is removing waits for
  that removal, and is neither removed nor counted): the cache keeps the
  test, and the removal is tried again at the next `flush`, sign-out
  (`clearAuthorized`, `removeWhere` with `forSignOut`) and `close`, until
  nothing that the test matches is left or a `clear` works. An
  `IndexedDbStore` that works in memory tells the other tabs of the site a
  clear of all at such a removal, as at a `clear`. A subclass of
  `NetCache` that overrides `removeWhere` has to add the parameter.

### Behaviour changes

- `clearAuthorized` and `clear` delete files that `getFile` returned
  (see Fixes), also one that the app still uses: copy a file that must
  outlast the call before it. A `getFile` of an authorized
  request in progress at the call throws `NetCacheCancelledException`
  instead of returning a file.
- From the call of `clearAuthorized` or `clear` on (of a shared cache,
  `clear` alone), `NetCacheProxy` refuses the URLs that `urlFor` made
  before the call, also those made without headers (see Fixes): a player
  that still plays one, also media that needs no headers, gets 403 at
  its next request (a seek, the next HLS segment, a reload of a live
  playlist), also after a `clear` that only frees space. Make the URLs
  anew with `urlFor` when the call has returned. The requests for URLs
  made without headers that the proxy had accepted before the call go
  on, and the URLs of the proxy in an HLS playlist that one of them gets
  are refused.
- An entry that `put` or `putStream` stores in place of one stored for
  an authorized request keeps that mark, so that `clearAuthorized`
  removes it: also when that response has `Vary` values, since the entry
  of `put` has none and every GET request of the key gets it. Before, it
  lost it, and stayed after a sign-out. To store one without the mark,
  `remove` the key first. An entry with the mark is not stored when
  `clearAuthorized` or `clear` runs while the call is in progress, as the
  response of an authorized request is not; with
  `AuthorizedStorage.memoryOnly` and a store other than a `MemoryStore`,
  nor is one that took the mark only while the call ran (a response of
  an authorized request for its key was stored meanwhile).
- `clearAuthorized` with an `IndexedDbStore` reads the index of the
  database again before it removes (see Fixes): with 1,000 entries, this
  took 93 to 127 ms (in Chrome 158, compiled to JavaScript, on the Linux
  VM of the README's Performance section with nothing else running), and
  787 to 863 ms with 10,000, in slices.
- During `clearAuthorized` and `clear`, requests, `peek`, `contains`,
  `entries` and `storedHeaders` wait for the removal before they read the
  store (see Fixes), for `responseTimeout` + `idleTimeout` at most: with a
  store that takes long to remove (many entries, for example), they take
  longer than before.
- `storedHeaders` of an entry that holds only some of its headers returns
  null when another version is stored in its place (it gave the headers
  of that version), or when the cache does not return what is stored (a
  response that a sign-out could not remove).
- A `clear` that the store cannot empty still throws what the store
  threw, and now gives `onError` that failure as well, once: as a
  `NetCacheStoreException` whose `incompleteClear` is
  `CacheClearScope.all` and whose `cause` is what the store threw (or as
  it is, when the store threw such an exception). An app that watches
  `incompleteClear` in `onError` learns of it there too. Before,
  `onError` did not get it.
- `DiskStore.removePartial` throws a `NetCacheStoreException` when a
  file of the part cannot be deleted (see Fixes); the next call for the
  key tries again to delete it. A call of the cache that drops a part
  (a `remove`, or a download that replaces the part, for example) and
  cannot delete its files then gives the `onError` of the cache that
  error; before, the store only logged a warning.
- `CacheEntry.varyValues` holds the hash of each value (see Fixes), as
  base64url without padding; a header that the request did not send is
  still null, and the mark of a response to a POST request is unchanged.
  `CacheEntry.id` is made from the values, as before. A `DiskStore`
  directory (index format 8 to 9) and an `IndexedDbStore` database
  (format 2 to 3) of 0.1.0 or 0.2.0 are written anew with the hashes when
  0.2.1 opens them, and the parts of interrupted downloads that those
  versions kept are deleted (those downloads start again). When that
  cannot be written, a `DiskStore` adds nothing to its index file and
  tries again at each flush (and at `clearAuthorized` and `clear`, which
  delete the file when it still cannot be written, and at a close after
  them when they could not: the next start then begins empty), and an
  `IndexedDbStore` works in memory until the next page load. The records
  with the values that a tab of an earlier version, still open, writes
  into a database of 0.2.1 are written anew with the hashes when a store
  opens the database, and when it reads its index again before a sign-out.
  A store of your own keeps the values that an earlier version gave it
  until each entry is replaced or removed; such an entry no longer matches
  a request. A `DiskStore` or an `IndexedDbStore` that an earlier version
  opens after 0.2.1 starts empty.
- `clearAuthorized` returns how many entries it removed: one that the
  store could not remove is no longer counted. `clearAuthorizedKeys`
  still returns the key of each entry, those too. The failures of those
  removals reach `onError` in one error with `incompleteClear` (see
  Fixes), instead of one error for each, together with a failure of
  `CacheStore.beforeClear` in the same call. `flush` and `close` report
  such an error too while those responses are still there; `entries()`,
  `removeWhere` and `remove` leave them out.
- `DiskStore.findIds` and `DiskStore.partialBodies` return none, instead
  of throwing what opening threw, for a store without `fallbackToMemory`
  that could not open its directory: it keeps nothing. So the
  `incompleteClear` of a sign-out with such a store tells only what
  `beforeClear` could not delete (the bodies and headers that it cannot
  delete once the index file and the files that describe partial bodies
  are gone go only to the `onError` of the store, without
  `incompleteClear`; the cache's `onError` also gets what the store's
  other operations throw), and the cache's `removeWhere` removes nothing
  from it without an error.
- `DiskStore.isDiskAvailable()` returns false, and no longer throws what
  opening threw, for a store without `fallbackToMemory` that could not
  open its directory. It still throws a `StateError` once the store is
  closed.
- A call of `close` on a `NetCache` or a `DiskStore` whose first call has
  not ended waits for it (see Fixes), 10 seconds at most: then it logs a
  warning and returns while the first one goes on. A call made from
  within the first one, or from a timer or future that code it runs
  started (a store that closes its cache when it closes, `onError`,
  `onLog`), returns at once, as before. A listener of
  `NetCache.updates` that awaits `close` inside an `await for` loop over
  `updates`, while another call closes the cache, waits the 10 seconds:
  the first call, which closes that stream, waits for that listener.
- `DiskStore.flush`, `clear` and `close`, and with them `flush`,
  `clearAuthorized`, `clear` and `close` of the cache, wait 1 second at
  most for the reads of bodies whose streams were cancelled before their
  end to close their files (see Fixes). A read that goes on is not
  waited for, nor the read of an encrypted body that still waits for a
  file slot. A `flush` waits for them once it has written and synced the
  index, so that the wait does not hold back what an app that goes to
  the background flushes.
- A `DiskStore` does not open a directory that no store has used (it has
  no `index` file) when it holds an `index` that is not a file, or when
  one of the folders that the store empties there (`data`, `files`,
  `headers`, `partial`, `tmp`) is not a folder, or holds a folder or a
  file whose name is not of the forms of the store's files: its operations
  throw a `NetCacheStoreException` that names the folder or the `index`
  (with, when a folder holds what is not the store's, how many such items
  there are and the name of one) and says to give the store a directory of
  its own, or to empty that folder (or move away what is not a folder, or
  the `index`), and nothing there is deleted (the store writes only its
  lock file, `lock`, there; with `fallbackToMemory`, the store works in
  memory). The files that a system writes in the folders that it shows
  (`.DS_Store`, those whose names start with `._`, `Thumbs.db` and
  `desktop.ini`) do not count: the store deletes them as it deletes the
  other files there. A sign-out or a clear then deletes only the files of
  the store's names there. Before, the store deleted what those folders
  held, folders too, when it opened: an app that passed one of its own
  directories lost its folders of these names. A directory that a store
  has used opens as before, also one whose index file went and that holds
  only files of the store (with the ids that `NetCache` gives, or with a
  cipher).
- `getFile` of a cache whose `DiskStore` could not open its directory
  (its operations throw) writes its files where it does for a store that
  works in memory, and no longer in the `files` folder of that directory,
  whose files older than `temporaryFileLifetime` it deleted.

### Changes

- Requires `http` 1.7.0 or later. With 1.6.0, the client of `http` on
  the VM, mobile and desktop gave a relative URL as that of a response
  after a relative redirect: `NetCacheProxy` then left the URIs of an
  HLS playlist reached that way as they were, so that the player fetched
  its keys through the proxy, which stored them (keys are not meant to
  pass through it). And a response that the cache cancelled before it
  read its body (a `206` or `416` that does not continue a part, a
  response whose readers all left as it arrived) kept its connection
  open.
- Requires `http_parser` 4.1.3 or later. Before 4.1.2, the parse of the
  `Content-Type` of each response that the cache receives (stored or not,
  also for `getFile`) could take seconds or longer for a crafted value.
  Before 4.1.3, `post`, when it sets the charset of a `Content-Type` that
  it was given, could send that header in a wrong form (with a quoted
  value that holds a backslash, or an empty one).
- A `DiskStore` opens in less time: it reads its index and the parts of
  interrupted downloads while it writes its owner file, makes its
  directories and deletes what earlier runs left, and it no longer deletes
  and makes again its directories of temporary files when they are empty.
  The steps that change the directory run in the same order as before,
  each only once those before it succeeded, so an open that fails ends as
  before, with the same error. Every step ends before the first read or
  write of the store.
- The log messages that say that a wait gave up ("did not wait longer
  than", "did not stop within") give a limit under a second in
  milliseconds. They said `0 s`.
- A `beforeClear` of all that no `clear` of a `DiskStore` follows (that
  of a `removeWhere` with `forSignOut`) lets the mark of the removal (the
  file `pending-clear`) go at `clearsDone`, once the removal is written.
  After a `clear` that failed, the mark stays until a clear empties the
  store, as before.
- A `DiskStore` tries again the deletes that failed (files in use, as on
  Windows) up to 16 at a time at each `flush` and as it closes, as it
  deletes in the background, and no longer one by one: on Windows, each
  delete that fails waits for its retries, about 0.4 s, so a flush after
  the removal of many such files took that long for each of them.
- A `DiskStore` also tries again up to 16 of the deletes that failed
  after each flush that it starts by itself (the next such flush tries the
  others first), so that they no longer wait for a `flush` of the app or
  the close; not that of the metadata file of an interrupted download,
  whose name the part of a new download of the same response uses.
  `close` waits for those in progress.
- `trim`, also the automatic one, frees the cache's write lock between
  its steps: the store of a response, `put`, `clear`, the sign-outs and
  `close` wait for one step, not for the whole trim, and a write leaves
  its eviction to a trim that is evicting. The `flush` of a `DiskStore`
  waits for the deletes of the files removed before it, no longer also
  for those that a trim removes meanwhile. With 50,000 entries not used
  for `maxUnusedAge` in a `DiskStore` (a Linux VM with 4 vCPUs, AOT,
  median of 4 runs), the store of a response waited 10 ms (3.2 s before),
  and `clearAuthorized` returned after 53 ms (3.2 s before; 41 ms with no
  trim running). The trim takes as long as before. The eviction that a
  write starts when the store goes over its limits still runs to its end
  before the next write (0.6 s for 5,000 of 50,000 entries).

## 0.2.0

This version fixes cases in which a response of a user who had signed out
(`clearAuthorized`, `clear`) was found again at the next start of the app:
see Fixes. They are in 0.1.0 too: move from 0.1.0 to this version.

### Moving from 0.1.x

No API was removed or changed. New, for tests: `runCacheWorkWithoutTimers`
and `runCacheWorkWithTimers` (`package:net_cache/testing.dart`),
`DiskStore.debugTakenByAnotherStore` and
`DiskStore.debugRetryOnNoPlatform`. What to look at in an app and its
tests:

- Code that reads `cache.store`, `cache.updates` or the log right after a
  response: call `await cache.flush()` first. A response now ends before
  its body is stored.
- Widget tests, and tests with `package:fake_async`, whose own fake client
  sends a body of 512 KB or more in one chunk (a `MockClient` of
  `package:http`, for example): call `runCacheWorkWithoutTimers` in
  `setUp` and `runCacheWorkWithTimers` in `tearDown`, or add one
  `await tester.pump(Duration.zero);` (`async.elapse(Duration.zero);`
  with `fake_async`) once the response is read (see Testing in the
  README). Tests with `FakeNetwork` need neither, unless
  they give it a body as a stream with such a chunk.
- Tests that expect `FakeNetwork` to send a body in one chunk: it sends
  parts of 64 KB at most.
- Code that changes the bytes of a chunk of a response stream in place, a
  custom store or `StoreCipher` that changes the bytes it is given, an
  `http.Client` that reuses the lists it yields: copy the bytes first.
- Code that keeps values of `CacheEntry.digest` from 0.1.x to compare
  with: the values change. The entries that 0.1.x stored are still read.
- Code that cancels a request (`abortTrigger`, or an
  `http.AbortableRequest`) and handles the error: a request cancelled
  while it waits for a body that is being stored now fails from `send`,
  with `NetCacheCancelledException`. Before, `send` returned the
  response, and its stream failed.
- Code that counts on the time that `close` takes: it now waits for the
  bodies that arrived whole to be stored, 5 seconds at most.
- Code that calls `close` right after a method of the cache that it did
  not wait for: wait for that call first (`await`). Followed by `close`
  in the same turn, `removeWhere` now fails with a `StateError` and
  removes nothing, and `peek`, `contains`, `entries`, `count`,
  `totalBytes` and `trim` fail with a `StateError`. In 0.1.0 these calls
  returned, and `removeWhere` was not certain to remove either: on a
  `DiskStore`, how much it removed, and the number it returned, depended
  on timing. A `remove` that `close` follows that way fails with a
  `StateError` and removes nothing while the body of a response that was
  read is not stored yet (right after a response came from the network
  and while it is being stored; in 0.1.0 it removed then). At other
  times it is not certain to remove every response of its URL, in this
  version as in 0.1.0: when the URL had several (variants, or entries
  under other keys), some stayed, also when the call returned the number
  of all.
- Code that signs the user out with `clearAuthorized`: nothing to change
  in the call. Check the order around it: the credentials cleared or
  replaced before the call, the requests of the next user started when
  it has returned (see Signing out in the README). The call now also
  stops the downloads of that user from being written and has the store
  write before it returns, so it takes the time of a `flush` more.
- Code that calls `clear` with a `DiskStore`: the call now throws when
  the store cannot read its owner file (it cannot tell whose the
  directory is), after it removed the responses of authorized requests
  (see Fixes).
- Code that gives a player a URL of `NetCacheProxy.urlFor` made with
  `headers`, and goes on using it after `clearAuthorized` or `clear`: make
  the URL anew after the call. The one made before is refused with 403
  (see Fixes).
- Code or tests that expect an error for `onError` when the cache
  directory was deleted while the app runs: a `DiskStore` that finds its
  directory deleted when it writes its index now makes it again and
  writes the index, with no error. Before, that write failed first.

### Behaviour changes

These change mostly what an app or its tests see right after a response.

- A response ends as soon as its whole body arrived, and is stored right
  after. The next requests for the same response, the methods of the
  cache that read or change single entries (`peek`, `contains`,
  `entries`, `count`, `totalBytes`, `remove`, `removeWhere`, `put`,
  `putStream`, `trim`, `flush`), `prefetch`, `prefetchWithInfo` and
  `close` wait for it (for a time of the order of `responseTimeout` +
  `idleTimeout` at most, after which they go on without it; a request
  for the same response, about twice that with a store that never ends
  storing it; `close` 5 seconds). When the cache closes while they wait:
  a request for the same response fails with `NetCacheCancelledException`
  at once, like the requests in progress (`prefetch` returns false);
  `peek`, `contains`, `entries`, `count`, `totalBytes`, `remove`,
  `removeWhere`, `put`, `putStream` and `trim` fail as closed (a
  `StateError`), and `flush` returns, once the body is stored or dropped;
  a `prefetch` or `prefetchWithInfo` that waits for the body it read
  itself returns as usual, also when that body is dropped. A request
  that is cancelled while it waits fails with `NetCacheCancelledException`
  from `send`, like one cancelled before its response starts (before, the
  response was stored by then: `send` returned it, and its stream failed).
  `clear` and `clearAuthorized` do not wait: a response that ended before
  them and is not stored yet is not stored (for `clearAuthorized`, one of
  an authorized request, as for the requests in progress). Code that
  reads `cache.store` directly right after a response, or another cache
  over the same store (another tab, isolate or process), sees it once it
  is stored: the cache that fetched it calls `flush` first.
- A method that went on without a response, after the time above, says so
  in the log (info; a warning for `flush` and `close`), and that response
  may then not be stored (the next request fetches it again): `remove`,
  `removeWhere`, `put` and `putStream`, and a response that invalidates
  stored ones (a 404 or 410, a successful unsafe request, a HEAD), keep
  the responses that were read before them and are not stored yet from
  being stored, so that nothing they removed comes back and nothing
  replaces what was put. `remove`, `put`, `putStream` and a response that
  invalidates stored ones do so as well for a response for the same URL
  that was read while they waited, also when their wait ended in time. A
  response that gave up waiting for an older
  response for the same URL to be stored is not stored itself, so that
  the older one never replaces it. One write has no limit: when such a
  response is being written to the store at that moment, a method that
  removes waits for it to end. As
  in 0.1.0, a store whose commit never ends still holds everything that
  takes the cache's write lock after it (`clear`, `clearAuthorized`,
  `put`, `trim`, the commits of other responses and the end of `close`).
- The `stored`, `updated`, `notModified` and `evicted` changes of
  `updates` that storing a response causes, its log record, and the
  `onError` report when storing it fails, come after the response ended:
  a test that subscribes right after a request can receive the change of
  that request (call `flush` before subscribing or checking).
- `close` waits up to 5 seconds for the bodies that arrived whole and
  stores them; before, it dropped them. Those not stored by then are
  dropped. Within the same 5 seconds it waits for the store to discard
  what the downloads that it cancelled wrote, and what a `clearAuthorized`
  or `clear` in progress was discarding: with a store that does not end a
  discard, `close` returns after those 5 seconds, with a warning in the
  log. A `clearAuthorized` or `clear` in progress removes what is stored
  before the store closes; when it has not come to that within the 5
  seconds (one called under the fake clock of a test that no longer runs,
  for example), `close` returns with a warning, and responses of
  authorized requests may still be stored: call `clearAuthorized` again
  when the cache is opened next.
- `clearAuthorized` and `clear` stop the write of a body of an authorized
  request that is being downloaded, or that was read and is not stored
  yet, at the call: what was written of it (a temporary file of a
  `DiskStore`) is deleted before the call returns (with a store that does
  not end that within `responseTimeout` + `idleTimeout`: when it ends, or
  when the store is opened next; when the cache is closed meanwhile:
  before `close` returns, which waits 5 seconds at most). The readers
  still get the rest of the
  body, except a reader that had fallen behind the others and would have
  read the rest from the store, which fails. A file that a reader is
  still reading stays until the reader has read it, or let go of it (with
  a response whose body is never read and that the app still holds: until
  the store is opened next; closing the cache does not delete that file):
  the body of a stored response, as in 0.1.0, and
  the part of an earlier download that such a request continues. Before,
  the body was written to the end and then dropped. A
  response of such a request that starts to arrive after the call is not
  written at all: its `CacheInfo.isStored` is false, with
  `NotStoredReason.authorized`.
- The chunks of a response stream reach the reader before the store
  writes them: do not change them in place (nor in a custom store or
  `StoreCipher`, which get views of the same bytes), and an `http.Client`
  must not reuse the lists it yields. The bytes that `get`,
  `getBytes` and `post` return are the caller's own (a body of one chunk
  is copied; before, a change of the bytes of a response served from
  memory changed the stored body).
- `CacheEntry.digest` is a fast 64-bit hash instead of the first 64 bits
  of a SHA-256 (see below), so its values change.
- When 512 KB or more of a body wait to be written at once (a large body
  sent in one chunk, as a fake client such as `MockClient` of
  `package:http` does; a network sends parts of 64 KB at most as a rule),
  they are written and digested in slices on timers of zero duration,
  which a test with a fake clock has to run or turn off: see "Moving from
  0.1.x" above, and Testing in the README.
- `FakeNetwork` (`package:net_cache/testing.dart`) sends a body given as
  a string or a list in parts of 64 KB at most, as a network does, instead
  of one chunk: such a body needs no timer, and progress is reported for
  each part. A body given as a stream arrives as it is.

### Fixes

- An entry of a `DiskStore` that was stored again and then removed, when
  the app ended before the index was written (within `flushDelay`, 1
  second by default), was found again at the next start as it was before
  it was stored again; this could be the response of a user who had signed
  out with `clearAuthorized`. In 0.1.0 too. The files of the version
  before are now deleted with the entry, and `clearAuthorized` has the
  store write its index (`CacheStore.flush`) before it returns: an app
  that ends right after it finds nothing of those responses at its next
  start, with the limits listed under Signing out in the README. A
  failure of that write goes to `onError` (to the `onError` of the store
  when a flush that the store had started by itself met it first), and
  the files of the removed responses are deleted all the same (a full
  disk). `remove` and
  `removeWhere` delete the files in the background as before: call `flush`
  to wait for them.
- A `clear` that the store fails (a `DiskStore` that cannot tell whose its
  directory is or cannot write its index, a store of your own that
  throws) still removes the responses of authorized requests, as
  `clearAuthorized` does, and `updates` gets the change of a
  `clearAuthorized`; then it throws what the store threw (`onError` does
  not get it as well; a failure of that removal is logged). A `close`
  that is called meanwhile closes the store after that removal. Before, the
  responses of the user who signed out stayed, and answered the next
  user's requests: a `DiskStore` whose owner file cannot be read fails
  its clear since this version, and a clear of a store of your own could
  fail in 0.1.0 too.
- After a clear that emptied a `DiskStore` in memory and could not write
  its empty index (and could not delete the files either: a directory
  that refuses writes for a while), the index file from before the clear
  stayed as it was, also once the directory could be written again: at
  the next start, every response from before the clear was back, and
  what was stored since the clear was not found. In 0.1.0 too. Now each
  flush first writes the index anew from what the store has in memory
  (what was stored since the clear), and only then adds to it; nothing
  is added to the file from before the clear. While that fails, the log
  and the `onError` of the store tell it once, and each `flush` of the
  cache that you call reports it to the `onError` of the cache. If the
  app ends before the directory can be written again, the next start
  still finds those responses: call `clear` again.
- A clear of a `DiskStore` that cannot delete some of its files (in use,
  or refused) still returns, and the log and the `onError` of the store
  now get one report with their number. Before, nothing told of it. The
  files of entries are not read any more, now or at the next start, and
  are deleted when the store is opened next. The
  part of an interrupted download that could not be deleted (by `clear`,
  or by `clearAuthorized`) is not used any more while the app runs, and
  the store tries again at each `flush` that you call, at a
  `clearAuthorized` and when it closes (not at the flushes that it
  starts by itself); if the app
  ends while it is still there, the next start finds it, and a request
  for its URL may continue the download from it when the server answers
  that it still has the same version (as in 0.1.0). A clear that fails
  as well (the index cannot be written either) tells the number of
  those files in the log of the store only.
- A write to the index file of a `DiskStore` that failed (a full disk,
  for example) lost the records of that write, also once the store wrote
  to its index again: a response that `clearAuthorized` had removed, and
  whose files could not be deleted either, was found again at the next
  start. And when a part of the records had been written, nothing that
  the store added to the file later in that run could be read at the
  next start: a removal among it left its response to be found again,
  if its files had not been deleted. In 0.1.0 too. Now nothing is added
  to the index file after a write to it failed: the next flush (one
  that the store starts by itself, `flush`, `clearAuthorized`, `close`)
  writes the index anew from the entries in memory, in the steps of a
  compaction, and only then adds to it. Not to return a response that
  was removed comes before keeping what is stored: until the index can
  be written anew (which needs room for a new index file), what is
  stored is known in memory only, and is downloaded again if the app
  ends before. While that fails, the log and the `onError` of the store
  tell it once, as after a clear that failed, and the store tries again
  by itself: first after `flushDelay`, then at intervals that double, of
  1 second at least and 60 seconds at most, and after that when it
  changes next (an attempt writes the whole index). `flush`,
  `clearAuthorized` and `close` try at once; an attempt of theirs that
  fails widens the interval too, and the store goes on from there. A
  program does not end while such an attempt waits (about two minutes in
  all): command-line tools and tests call `close()` before they end. The
  same now happens when the index file cannot be opened again to add to
  it, after a compaction, after a clear or after the directories of the
  store were made again: before, the store told it once and then wrote
  nothing to its index for the rest of the run, also when `flush` was
  called. An app that ends right after a `clearAuthorized` that could
  neither delete the files nor write the index, before the store has
  flushed again, still finds those responses at its next start.
- A flush of a `DiskStore` that cannot tell whose the directory is (its
  owner file cannot be read for a while: a volume that refuses
  everything) writes nothing, and what waited to be written, the
  removals of a `clearAuthorized` among it, then waited for the next
  change of the store: an app that ended without one found the
  responses of the user who had signed out at its next start, when their
  files could not be deleted either. (0.1.0 did not check the owner, and
  lost the records of such a write.) Now the store flushes again by
  itself while something waits to be written, at the same intervals as
  above; each such flush that fails is told (a warning in the log and a
  call to the `onError` of the store).
- What was removed from a `DiskStore` while its `close` was writing (a
  `remove` still in progress, for example) was not written: a response
  removed then, whose files could not be deleted either, was found again
  at the next start. In 0.1.0 too. `close` now writes once more when
  something waits after its write. What reaches the store once its last
  write began (during the second write, or after the last one, while the
  store waits for the files to be deleted) may still not be written:
  wait for your calls in progress before you close the cache.
- A `clear` of a `DiskStore` that an `update` of the indexed fields of an
  entry reached at one moment (while the clear closed its index file)
  wrote that update to its empty index: the next start listed an entry
  that the clear had removed, and returned its response when the files
  could not be deleted either. Only a store that is used without a
  cache met this: a `NetCache` calls the two under one lock.
- A 404 or 410 that the cache remembers (`errorCacheDuration`) was still
  answered after a later request for the URL (a reload, for example) got
  another response. In 0.1.0 too. A response other than a 404, a 410 or a
  5xx to a GET that may write to the cache, and a 200 to a HEAD, now
  forget the 404 or 410 that is remembered when they arrive.
- `close` returned before the store had discarded what the downloads
  that it cancelled had written: the temporary files of a `DiskStore` were
  still there for a moment. With a store that never ended such a discard
  (a custom store), it did not return at all when the part of the download
  would have been kept. In 0.1.0 too. `close` now waits for every write
  to end (stored, kept or discarded) before it closes the store, within
  its 5 seconds, and does not hold the cache's write lock for a discard
  meanwhile. A discard that started under that lock before the close (of
  a response that was kept from being stored or whose commit failed, or of
  a `put` that waited for the lock) still holds it: a store that never
  ends it keeps the cache from closing.
- `close` did not cancel a reader that had joined the download of another
  request, once the garbage collector had run: the download went on in
  the closed cache, `close` took its 5 seconds, and a temporary file of
  a `DiskStore` stayed. In 0.1.0 too.
- A response that arrived in the moment the cache closed, or its one
  reader left, was never ended: `close` took its 5 seconds, and what was
  written of the body stayed until the store was opened next. In 0.1.0
  too.
- A download that continued an interrupted one, and whose kept part could
  no longer be read at that moment (its file had been deleted by
  something else, for example), failed and kept its connection. After
  `maxConnectionsPerHost` such failures for a host (6 by default), the
  requests to that host got no answer any more, and after
  `maxConnections` in all (12), no request did, until the cache was
  closed. In 0.1.0 too.
- A `NetCacheProxy` went on sending the `headers` given to `urlFor` after
  the user signed out: a player that still used such a URL fetched with
  the credentials of the user who had signed out, and the response was
  stored again, and returned for that URL to the next user. In 0.1.0 too.
  `clearAuthorized` and `clear` (of a shared cache, `clear` alone:
  `clearAuthorized` does nothing there) now make those URLs unusable:
  from the call on, the proxy answers the requests that come for them
  with 403 and sends nothing for them. It closes the connections of the
  requests that it had accepted before the call, once the call has
  removed the responses from the store; a download that another request
  of the app shares goes on for that request. Until they are ended, the
  requests of the proxy can still reach the server with those headers
  (such as one that waited to be sent, a retry or a revalidation), and a
  request to the server for one of them can also start afterwards (such
  as a revalidation in the background). Make the URLs anew for the next
  user, and use them when the call has returned; a URL made without
  `headers` goes on working.
- A `DiskStore` that was closed while it compacted its index did not write
  what was stored or removed during the compaction: at the next start,
  the entries stored meanwhile were missing and those removed were back.
  In 0.1.0 too.

### Changes

- A response no longer waits for its body to be stored: with many
  requests at once, each one no longer waits for the bodies stored before
  it. A `DiskStore` moves the files of a new entry in place before the
  cache's write lock, which then only records them.
- A downloaded chunk reaches the readers (and a player behind the proxy)
  before it is written to the store and digested; large chunks are written
  and digested in slices, so that a first chunk of several MB no longer
  delays the first bytes nor holds up the event loop. A download pauses
  while more than 16 MB wait to be written.
- The digest of a stored body (`CacheEntry.digest`) is a fast 64-bit hash
  instead of the first 64 bits of a SHA-256, which took most of the time of
  a first fetch of a large body (on the VM and on the web, with the same
  values). An entry stored by 0.1.0 and stored again with the same content
  is reported once as `updated` instead of `notModified`.
- A `DiskStore` that works in memory because a store of another process
  took its directory, after the directory was deleted while it ran,
  deletes the files of its own entries and of its writes in progress
  there (those of authorized responses included), no file that the other
  store wrote, and no longer writes to the index. Before, they stayed until a
  store opened the directory again. A file that cannot be deleted is
  logged (a warning, once for each file; debug when it was gone already,
  and for the files that a clear reports together: see Fixes). The
  metadata file of a partial body
  still stays until then (its name is fixed; it holds the URL with its
  query, the response headers and whether the request was authorized);
  the body of the partial body is deleted.
- A cache over a `MemoryStore` that was made outside the fake clock of a
  widget test (in `setUp`, or once for several tests) works there with
  the pumps of the test alone, for its requests. Before, its first
  request did not end without real time (`tester.runAsync`). (The methods
  that go through the entries, such as `clearAuthorized`, can wait for a
  timer of zero duration there, as in 0.1.0: see Testing in the README.)
- A body whose last reader leaves once every byte of its `Content-Length`
  arrived, before the stream ends, is stored whole. Before, it was kept as
  a partial body or dropped, and the next request used the network.
- A partial body whose files went with the cache directory (deleted while
  the app runs) is downloaded again. Before, the request that continued it
  failed once with a `PathNotFoundException`.
- A `DiskStore` that closes while a commit is prepared, or a partial body
  is kept, waits for it and leaves no file of that entry. (The temporary
  file of a writer that did not end goes when the writer ends, or when a
  store opens the directory.)
- A request that comes once a download failed (its reader got the error,
  or left) continues it: it waits for the part received to be kept.
  Before, it downloaded everything again and left that part beside the
  entry. That still happens, as in 0.1.0, to a request that came while the
  body was still arriving, or in the very moment it failed. A `clear`
  right after a download failed no longer leaves that part in the store.
- A `DiskStore` whose directory was deleted and then made again by a
  store of another process checks before it writes its index (each
  flush, within `flushDelay` after a change) or clears: it restores the
  directory first, and works in memory if the other store holds it,
  instead of emptying that store's directory or replacing its index
  (unless the other store takes the directory between the check and the
  end of that work, or while this store opens). When the store cannot
  tell (its owner file cannot be read, for a reason other than being
  gone), the flush or clear fails: the store writes to no index and does
  not leave the directory, a clear deletes nothing, and a flush deletes
  only files of its own, by their names (those of the versions of
  entries that it replaced, so that a response removed by a sign-out is
  not found at the next start). The removal of an entry deletes that
  entry's own files by their names then too, as always (so a
  `NetCache.clear` that fails this way still removes the responses of
  authorized requests: see Fixes). The store checks
  again at the next flush or clear; the next change of the store starts
  a flush. It also works in memory
  when it locks its directory again and cannot write its owner file there
  (a full disk), and when a clear cannot lock the directory again: the
  clear then deletes the store's own files and fails. `close` restores
  nothing: a directory that was deleted stays deleted. A flush that finds
  the directory deleted makes it again and writes the index, with no
  error for `onError`; before, the write failed first.

## 0.1.0

- First release: an HTTP cache for `package:http` clients that follows
  RFC 9111 for a private cache or, with `shared: true`, a shared cache, with `stale-while-revalidate`,
  `stale-if-error` and `immutable`.
- Memory store on every platform, disk store on Android, iOS, macOS,
  Windows and Linux, and IndexedDB store on the web.
- Cache policies, heuristic freshness, retention limits, retries,
  timeouts, connection limits, request deduplication, cache management and
  change notifications.
- Responses to read-only POST requests (GraphQL, search APIs), stored only
  for requests with `CachePost`.
- Single byte ranges answered with 206 (or 416) from stored bodies.
- Interrupted downloads continue where they stopped (`ResumeOptions`),
  with `Range` and `If-Range`, from partial bodies that `DiskStore` keeps.
- `NetCacheProxy` (`package:net_cache/proxy.dart`): a local HTTP proxy
  for video and audio players, with ranges, cancellation when the player
  disconnects, and HLS playlist rewriting.
- `IndexedDbStore` (`package:net_cache/web.dart`): a persistent store for
  the web in IndexedDB, for JavaScript and WebAssembly.
- Encryption of `DiskStore` with a cipher that the app passes
  (`StoreCipher`): bodies, response headers and index records are
  encrypted, and file names are HMACs of the entry ids.
- Clients of other HTTP libraries work wrapped in an `http.BaseClient`,
  or call a `CachingClient` from their interceptors (see the README).
- `package:net_cache/testing.dart` with a fake network and clock, and
  `InsecureTestCipher` for tests of an encrypted store.
