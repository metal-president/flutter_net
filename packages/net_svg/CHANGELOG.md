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
