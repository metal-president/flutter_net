# flutter_net

HTTP caching and network images for Dart and Flutter.

| Package | What it does |
| --- | --- |
| [`net_cache`](packages/net_cache) | An HTTP cache for `package:http` clients that follows the HTTP caching standard (RFC 9111) for a private cache, in memory or on disk. Pure Dart. |
| [`net_image`](packages/net_image) | Network images for Flutter, cached with `net_cache` and decoded at the displayed size. |
| [`net_svg`](packages/net_svg) | SVG images for `net_image`: `NetImage(url)` shows SVG responses too. |
| [`net_http`](packages/net_http) | The native HTTP client of each platform (NSURLSession, Cronet) as an `http.Client`, with its own cache turned off for use with `net_cache`. |

Each package's README explains how to use it.

## Development

This repository is a [Dart pub workspace](https://dart.dev/tools/pub/workspaces).
The Flutter version is pinned with [FVM](https://fvm.app) (`.fvmrc`):

```bash
fvm flutter pub get
```

See [docs/development.md](docs/development.md) for development and
[docs/releasing.md](docs/releasing.md) for releases. Report security issues
as described in [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
