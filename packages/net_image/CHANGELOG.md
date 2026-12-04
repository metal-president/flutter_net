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
