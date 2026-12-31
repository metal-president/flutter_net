## 0.2.1

### Fixes

- An SVG that was made for it could take very long, or much memory, to
  parse. Now an SVG is checked before it is parsed, and its parser is ended
  when it takes too long.
- Many SVG files that take very long, or much memory, to draw are refused
  now, but not all of them. The limits are for each SVG: one that is shown in
  many places takes its time and memory for each of them.
- If your app shows SVG files that others can choose, move to this version.
  Show only those from sources that you trust, or convert them to PNG or WebP
  on your server. "When others can upload SVG files" in the README tells what
  else helps, such as a limit for the size of downloads.
- An SVG that states no size, or one that is not valid, is cut off at the size
  in which it is shown, as in browsers. That is 300 × 150, for example for an
  SVG with a `width` and a `height` in percent and no `viewBox`. The units `mm`,
  `cm` and `in` are not read either, unlike in browsers. To show more of such an
  SVG, add a `viewBox` to it.
- An SVG with a line break or a tab in its `viewBox` or in a
  `stroke-dasharray` is drawn now (from `xml` 7.2.0).

### Added

- `SvgOptions(trusted: true)`: shows an SVG that you chose yourself also when
  it has more layers, or takes more to draw, than the new limits allow. Never
  set it for files that users upload, even from your own server. "An SVG that
  you chose yourself" in the README tells more.
- `SvgWorkerException`, a `SvgFormatException`: on the web, the worker that
  parses SVG did not start. See "On the web" below.

### SVG files that are no longer drawn

These fail with a `NetImageDecodeException` now, also where 0.2.0 drew
them. "Limits and errors" in the README has the details, and how to see
the reason.

- An SVG with a value in a `stroke-dasharray` that SVG does not allow.
- An SVG with a filter of more than 16 layers.
- An SVG with a gradient whose colors are not found: it has no `<stop>`, and no
  `href` to a gradient with one. The `href` is only read when the element has no
  end tag, as in `<linearGradient id="b" href="#a"/>`. Before, the rest of such
  an SVG could show.
- An SVG with a line more than 10,000 times as wide as the SVG.
- An SVG with thousands of lines that go through much of it, as in a detailed
  map or a technical drawing, unless `SvgOptions(trusted: true)` says that you
  chose it yourself.
- An SVG with one side more than 10,000 times as long as the other, or of more
  than 1,000,000,000.
- An SVG with more than 65,535 different shapes, colors, gradients or texts.
- An SVG with very many elements (from about 200,000 on also when they are not
  drawn) or dashes, with very long values, with a size or a position of more
  than 1,000,000,000, with very large embedded images, or with very large or
  very long patterns.
- An SVG with many layers, masks or shadows: with more than 16 layers as large
  as the SVG, more than 400 of any size (fewer when the SVG also has large
  layers), or too much to draw in one frame. This can be a correct illustration
  from a design tool that uses masks, groups with an opacity, blend modes or
  blurs many times. If you chose it yourself, show it with
  `SvgOptions(trusted: true)`. Otherwise use fewer of them, or convert it to PNG
  or WebP. The error says what was too much.
- Some correct SVG files with images or texts in groups with an opacity or a
  blend mode, even small ones: an image or a text there counts as if it filled
  the SVG. Refused are, for example, 16 groups with an opacity and a text in
  each (17 with an image), 6 groups with a blend mode and a text in each (9 with
  an image), or a single group with a blend mode and 14 texts. If you chose the
  SVG yourself, show it with `SvgOptions(trusted: true)`.
- An SVG that needs much memory, or much time to draw, while others that do
  are shown, and with Skia or Skwasm up to a minute longer. Its own old version
  counts too when it is loaded again, or when its `SvgOptions` change, such as
  the `currentColor` for a dark theme. It does not show by itself once there is
  room, but can be loaded again. "Limits and errors" in the README has ways
  around it.
- An SVG with an embedded image whose size cannot be read. Before, release
  builds drew the rest of it.
- An SVG that is not parsed within 5 seconds, and 2 more for each megabyte
  of its size (not in debug builds, except on the web), or whose embedded
  images are not decoded in 30 seconds more.
- An SVG during whose parsing the app takes more than 512 MB of memory, two
  times (not in debug builds and not on the web).
- An SVG with a DOCTYPE whose declarations do not end, or with more than
  one DOCTYPE that has declarations. A DOCTYPE in a comment or in CDATA
  counts too, so an SVG with one there can fail, or lose that text.

### On the web

- The limits on patterns and embedded images are lower on the web than on
  other platforms: 6 × 1024 × 1024 pixels for one SVG, and 96 MB for all
  parsed SVG images together. So an SVG with an embedded photo of 3840 × 2160
  or 3264 × 2448 pixels, which 0.2.0 showed, no longer shows on the web. One
  of 2592 × 1944 pixels does. Make the photo smaller before you embed it, or
  show it as JPEG or WebP, not embedded in an SVG.
- SVG is parsed in a web worker, no longer on the page. Its script is an
  asset of the package that only web builds have. When the worker cannot
  start, SVG images fail to decode, and the `cause` is an
  `SvgWorkerException`. A page that is open while you update the app can need to
  be loaded again: `needsReload` of that exception is true then.
- A page with a `Content-Security-Policy` must allow the worker: add `'self'`
  to `worker-src`, `net_svg` to a `trusted-types` list and, for SVG files
  with embedded images, `blob:` to `img-src`. "On the web" in the README has
  the details.
- A widget test that shows an SVG in a browser has to wait for it in
  `tester.runAsync`.

### Other changes

- At most two SVG images are parsed at once: the smallest file of those that
  wait, and the one that has waited longest. On the web, files of more than
  64 KB are parsed one after the other. So a screen with many large SVG files
  can take longer until all of them show, and its icons show earlier.
- An SVG that failed is not parsed again for a while: "Limits and errors"
  in the README has the details.
- The `cause` of a `NetImageDecodeException` for an SVG that cannot be parsed
  is an `SvgFormatException` now, with the message of the parser.
- What the parser prints, such as a `font-weight` that is not valid, is no
  longer in the log of profile and release builds, except on the web.
- SVG images that no widget shows leave the memory earlier when all of them
  need much of it, or much time to draw. For that, the image cache of Flutter
  can be emptied too, at most once a minute, where Flutter draws with Skia
  instead of Impeller, or on the web with Skwasm. Images that a widget shows
  stay. The others are read and decoded again when they are shown, also those
  of `precacheImage` and `NetImage.precache`.
- The images in an SVG do not stay in the image cache of Flutter.
- An SVG with a side of less than 0.1 units has a larger size of its own: that
  side is 0.1, and the other one is larger too. It matters only for a `NetImage`
  without a `width` and a `height`.

### Dependencies

- Requires `flutter_svg` 2.6.0 and `vector_graphics` 1.3.2 or later. They draw
  the blurs that `vector_graphics_compiler` reads from an SVG; older ones drew
  shadows without their blur.
- Requires `xml` 7.2.0 or later and `vector_graphics_compiler` 1.3.10 or
  later, which allows it. An app that needs an older `xml` stays on
  `net_svg` 0.2.0.
- Uses `crypto`, `vector_graphics_codec` and `web`, which were dependencies
  of its dependencies before.
- `net_svg` reads what `vector_graphics_compiler` writes. If a later version of
  it, or of `vector_graphics_codec`, writes something else, SVG images may not
  show until `net_svg` is updated or the app goes back to the version before.
  The error says so.
- Requires `net_cache` 0.2.1 and `net_image` 0.2.1.

## 0.2.0

- `net_cache` 0.2.0 and `net_image` 0.2.0 fix cases in which a response
  or an image of a user who had signed out was returned or shown again
  (in 0.1.0 too; see their changelogs): move from 0.1.0 to this version.
- Requires `net_image` 0.2.0, whose types `SvgFormat` and `SvgOptions`
  extend, and `net_cache` 0.2.0. No change in the code.

## 0.1.0

- First release: `svgFormat` for `NetImage.configure(formats: [...])`.
  `NetImage` and `NetImageProvider` detect SVG responses by
  `Content-Type` and content, draw them as vectors, keep parsed images in
  memory and rasterize them for `ImageProvider` uses.
- Compressed SVG (svgz) with `Content-Type: image/svg+xml` or a `.svgz`
  path, decompressed within `maxBytes`.
- `SvgOptions` (`currentColor`, `fontSize`, `clipToViewBox`) for every
  image with `SvgFormat(options:)`, or for one image with `formatOptions`.
