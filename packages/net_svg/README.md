# net_svg

SVG images for [`net_image`](https://pub.dev/packages/net_image). Register
the SVG format once, and `NetImage(url)` and `NetImageProvider(url)` show
SVG responses as well as other images, with the same caching,
placeholders, errors and updates. There is no separate SVG widget, so a
URL whose format is not known in advance needs only `NetImage`.

<!-- no-check -->
```dart
import 'package:net_image/net_image.dart';
import 'package:net_svg/net_svg.dart';

void main() {
  NetImage.configure(formats: [svgFormat]);
  runApp(const MyApp());
}
```

**Requirements:** Flutter 3.50 or later. Android 7.0 (API 24), iOS 15
and macOS 12 or later, Windows, Linux and the web. SVG is drawn with
[`flutter_svg`](https://pub.dev/packages/flutter_svg). Platform setup
(network permission and entitlements) is the same as for `net_image`.

> **Status:** 0.1.x. Breaking changes come with a new minor version
> (0.2.0).

## Contents

- [Getting started](#getting-started)
- [How SVG is detected](#how-svg-is-detected)
- [Display](#display)
- [In an ImageProvider](#in-an-imageprovider)
- [Limits and errors](#limits-and-errors)
- [On the web](#on-the-web)
- [Dependencies](#dependencies)
- [Maintenance](#maintenance)
- [License](#license)

## Getting started

```sh
flutter pub add net_image net_svg
```

Dart does not run code just because a library is imported, so register
the format before `runApp`, as above. The formats apply to the images
loaded after the call. Then:

```dart
const logo = NetImage('https://example.com/logo.svg', width: 120);
```

`NetImageLoadInfo.format` (in `onLoad`) is `'svg'` when an image was
shown as SVG, and null for other images.

Without the format, an SVG response fails with a `NetImageDecodeException`
whose message says how to add it.

## How SVG is detected

A response is SVG when its `Content-Type` is `image/svg+xml`, or when
its body starts with an `<svg>` element, after a byte order mark, white
space, an XML declaration, comments and a DOCTYPE. Only the first 4 KB
of the body are examined. The URL's extension is not used (except
`.svgz` for compressed files, see [Limits and
errors](#limits-and-errors)), and a body that starts like a PNG, JPEG,
GIF, WebP or BMP image is never SVG, so a wrong `Content-Type` (such as
`text/plain` or `application/octet-stream`) does not matter.

## Display

`NetImage` draws SVG as vectors, sharp at any size.

- `width`, `height`, `fit`, `alignment`, `matchTextDirection`,
  `semanticLabel`, `excludeFromSemantics`, `opacity` and `invertColors`
  apply as for other images. Without a `fit`, an SVG uses `BoxFit.contain`
  and fills its box, since it is sharp at any size (a raster image uses
  `BoxFit.scaleDown`, as `Image` does). A given `fit` applies to both.
  With `NetImage.provider`, the widget that paints the image (such as
  `DecorationImage`) chooses the fit.
- `color` and `colorBlendMode` apply as a color filter on the whole SVG
  (`BlendMode.srcIn` by default), for example to tint an icon.
- `repeat`, `centerSlice`, `filterQuality`, `isAntiAlias`, `resize` and
  `animate` only mean something for raster images and are ignored.
- Parsed SVG images are kept in memory (100 by default,
  `maxCachedImages` of `SvgFormat`), so an SVG shown again (in a list,
  after navigation, in a `Hero`) appears in the first frame without a
  placeholder or fade. A parsed image is used only while its stored
  response is fresh, and is dropped when the image is evicted, cleared,
  updated on the server or removed by `clearAuthorized()`. -
  `NetImage.precache` parses an SVG, so that it shows in the first
  frame.

`SvgFormat` sets the options for every SVG, and `formatOptions` those of
one image, overriding the values it sets:

```dart
NetImage.configure(
  formats: [
    const SvgFormat(
      maxBytes: 2 * 1024 * 1024,
      options: SvgOptions(clipToViewBox: false),
    ),
  ],
);
```

```dart
final icon = NetImage(
  'https://example.com/icon.svg',
  width: 24,
  formatOptions: [
    SvgOptions(currentColor: Theme.of(context).colorScheme.primary),
  ],
);
```

- `currentColor`: the color of `currentColor` in the SVG, for icons that
  take the color of the text around them (black by default). Unlike
  `color`, which paints every pixel of the image with one color, it keeps
  the other colors of the SVG.
- `fontSize`: the font size for `em` units and text without a size (14).
- `clipToViewBox`: whether drawing outside the `viewBox` is cut off
  (true).

Images with other options are parsed and kept in memory separately, and
are separate entries of Flutter's `ImageCache` for `NetImageProvider`
(which takes `formatOptions` too).

## In an ImageProvider

`NetImageProvider` (for `DecorationImage`, `CircleAvatar` and so on)
returns the SVG rasterized:

- at `resize: NetImageResize.exact(...)` when given, enlarging the SVG if
  needed;
- otherwise at the SVG's own `width` and `height`, else its `viewBox`,
  else 300 × 150;
- times the device pixel ratio, and never larger than the screen.

The image keeps the SVG's logical size whatever the size of the raster:
only its resolution changes.

The size never depends on where the image is drawn, so pass `resize` when
an SVG is shown large, such as a full-width `DecorationImage`:

```dart
final decoration = BoxDecoration(
  image: DecorationImage(
    image: NetImage.provider(
      'https://example.com/pattern.svg',
      resize: const NetImageResize.exact(width: 1200),
    ),
    fit: BoxFit.cover,
  ),
);
```

## Limits and errors

- A body larger than `maxBytes` (10 MB by default) is not parsed and fails
  with a `NetImageDecodeException`, like an SVG that cannot be parsed.
  As with other images, a stored body that fails to parse is removed and
  downloaded once more.
- External references in an SVG, such as `<image href="https://...">`,
  are not loaded, so an SVG never makes requests of its own. Images
  embedded as `data:` URLs are drawn.
- Compressed SVG files (svgz: a gzip body without `Content-Encoding`) are
  shown when the `Content-Type` is `image/svg+xml` or the path of the URL
  ends in `.svgz`. The decompressed body counts toward `maxBytes`: a
  small file that decompresses past it fails to decode.
- What can be drawn (CSS, filters, text, animation) is what `flutter_svg`
  supports. Some SVG files may not show as in a browser; for those,
  convert them to PNG or WebP on the server. A root element with a
  namespace prefix (`<svg:svg>`) is not supported.
- SVG is parsed in a background isolate in profile and release builds
  (on the main isolate in debug builds and on the web).

## On the web

SVG fetched with `http` is drawn like on other platforms. When CORS does
not allow reading an image, `net_image` shows it with an HTML `<img>`
element, and the browser draws the SVG: `color`, `colorBlendMode` and the
other paint arguments do not apply then.

## Dependencies

`net_svg` depends on `flutter_svg`, which depends (through
`vector_graphics_compiler`) on `xml` and `petitparser`. Those limit the
versions of `xml` an app can use (for example, at most 7.0.1); when an
app needs a newer `xml`, dependency resolution fails until they allow
it. `net_image` and
`net_cache` do not depend on `flutter_svg`.

## Maintenance

The package supports the Flutter versions listed under Requirements and is
tested on stable and beta. Changes are listed in the
[changelog](CHANGELOG.md); versions follow semantic versioning.

## License

MIT
