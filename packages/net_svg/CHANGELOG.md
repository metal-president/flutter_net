## 0.1.0

- First release: `svgFormat` for `NetImage.configure(formats: [...])`.
  `NetImage` and `NetImageProvider` detect SVG responses by
  `Content-Type` and content, draw them as vectors, keep parsed images in
  memory and rasterize them for `ImageProvider` uses.
- Compressed SVG (svgz) with `Content-Type: image/svg+xml` or a `.svgz`
  path, decompressed within `maxBytes`.
- `SvgOptions` (`currentColor`, `fontSize`, `clipToViewBox`) for every
  image with `SvgFormat(options:)`, or for one image with `formatOptions`.
