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
