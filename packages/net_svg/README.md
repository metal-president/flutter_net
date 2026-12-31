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

Show SVG files only from sources that you trust, or convert them to PNG or
WebP on your server: an SVG can take much time and memory to draw. Many
such files are refused, but not all (see
[Limits and errors](#limits-and-errors)).

**Requirements:** Flutter 3.50 or later. Android 7.0 (API 24), iOS 15
and macOS 12 or later, Windows, Linux and the web. SVG is drawn with
[`flutter_svg`](https://pub.dev/packages/flutter_svg). Platform setup
(network permission and entitlements) is the same as for `net_image`.

> **Status:** 0.2.x. Breaking changes come with a new minor version
> (0.3.0).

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
  updated on the server or removed by `clearAuthorized()`.
- `NetImage.precache` parses an SVG, so that it shows in the first
  frame.

`SvgFormat` sets the options for every SVG, and `formatOptions` those of
one image, overriding the values it sets:

```dart
NetImage.configure(
  formats: [
    const SvgFormat(
      maxBytes: 2 * 1024 * 1024,
      options: SvgOptions(fontSize: 16),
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
- `fontSize`: the font size for `em` units (14), except in the position of a
  text, where it is that of the text. Text without a size has 16.
- `clipToViewBox`: whether drawing outside the `viewBox` is cut off
  (true). The edge is smoothed: the pixel next to it can get some of the color
  of the SVG. Set it to false only for SVG images that you trust.
- `trusted`: whether you, the author of the app, chose the SVG and trust it.
  It [turns the drawing limits off](#an-svg-that-you-chose-yourself) (false).
  Never set it for files that users upload, even from your own server.

Images with other options are parsed and kept in memory separately, and
are separate entries of Flutter's `ImageCache` for `NetImageProvider`
(which takes `formatOptions` too).

## In an ImageProvider

`NetImageProvider` (for `DecorationImage`, `CircleAvatar` and so on)
returns the SVG rasterized:

- at `resize: NetImageResize.exact(...)` when given, enlarging the SVG if
  needed;
- otherwise at the size of the SVG's `viewBox`, else its own `width` and
  `height`, else 300 × 150;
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
- As with other images, a stored body that fails is removed and downloaded
  once more. That includes a correct SVG that is past a limit below, that
  the device was too busy to parse in its time, that was parsed while the
  app took much memory, or whose [web worker](#on-the-web) did not start.
  Until it is downloaded again, it does not show offline.
- An SVG with one of these is not drawn and fails in the same way. To show
  such a file, correct or simplify it, or convert it to PNG or WebP.
  - Very many elements, or very long values. Each is counted as often as it
    is read or drawn, also by a `use` element, a pattern, a mask, a clip
    path, a gradient or a filter. The limit is reached with about 500,000
    path segments, or with 20,000 to 60,000 shapes, depending on their size
    and attributes. What is not drawn counts too, such as an element that SVG
    does not know: the limit is then reached with about 200,000 elements, or
    fewer with many attributes.
  - A color like `rgb(1, 2, 3)` with more than 200 characters.
  - A text or a `font-family` of more than 65,535 bytes, or a gradient with
    more than 65,535 color stops.
  - A number of more than 1,000 characters in a `transform`.
  - More than 1,000,000 dashes, or fewer on very long curves.
  - A negative value in a `stroke-dasharray`, which [SVG does not
    allow](https://www.w3.org/TR/SVG2/painting.html#StrokeDashing).
  - A filter with more than 16 layers. The layers are the images that it
    merges; a result of a merge that is merged again counts with all of its
    images.
  - More than 16 layers in all, or in each other. A layer is an image that
    the renderer needs for a while: one for a group with an opacity, two for
    a mask, one more for a blend mode (more with a pattern), and two or three
    for a blur. In a group with a blend mode, each text counts again as large
    as the SVG, and each shape with its own size. A fill and a stroke count
    separately there, and so does each `tspan`. A `g` or a `use` in it counts
    like another group with a blend mode. In all, a small layer counts less
    than one: as much as it can fill of the screen of a phone when the SVG
    fills the screen, for example with `BoxFit.cover`. A blur of a shape that
    is larger than that counts as more. An image or a text in a layer counts as
    if it filled the SVG. Letters count too, each as a small layer. This is an
    SVG that uses masks, blend modes or blurs many times: draw what can be
    drawn without them as plain shapes, use a clip path in place of a mask, or
    convert the SVG.
  - More than 400 layers of any size. A group with an opacity and a shape with
    a blend mode each count as one, a mask as two, and a blur as three. A group
    with a blend mode counts as two, and one more for each shape in it. Fewer
    when the SVG also has large layers. A text with a blur or a blend mode of
    its own counts again for each part that can have another font or direction.
  - Too much to draw in one frame. All that is drawn counts, with how much of
    the SVG it fills. The limit is reached with about 500 shapes that fill
    the SVG, a thin line with 9,500 parts that go through all of it, 10
    shapes that fill it with a gradient of 100 colors, or 45,000 small letters
    in short texts, fewer when the `font-family` has many names.
  - A size or a position of more than 1,000,000,000, of the SVG or in the
    drawing, or one that is infinite or not a number, but not in a gradient.
  - A side that is more than 10,000 times as long as the other one.
  - More than 65,535 different shapes, colors, gradients or texts.
  - Patterns and embedded images with more than 16 × 1024 × 1024 pixels in
    all, or 6 × 1024 × 1024 on the web. Images count at their full size, each
    as at least 64 × 64. Or an image whose size cannot be read, or a pattern
    that is, in whole pixels, more than 2,048 times as long as it is wide, or
    as wide as it is long, or a pattern that is less than half a pixel wide
    or high.
  - A gradient whose colors are not found: it has no `<stop>`, and no `href` to
    a gradient with one. The `href` is only read when the element has no end
    tag, as in `<linearGradient id="b" href="#a"/>`.
  - A line more than 10,000 times as wide as the shorter side of the SVG, or of
    the pattern that it is in, with its `transform`.
  - A DOCTYPE with declarations (`<!DOCTYPE svg [...]>`) that do not end,
    or more than one such DOCTYPE.
- The limits for layers and for a frame are values for the screen of a phone.
  An SVG that fills a larger one, such as that of a tablet or a computer, takes
  more memory for its layers, and they do not promise how much an app uses.
  In a view that can be zoomed, such as an `InteractiveViewer`, show only SVG
  files that you trust.
- **The limits are for each SVG, not for each place that shows it.** An SVG that
  takes long, or much memory, to draw takes that again for each place on the
  screen, and the app can stop responding, or crash. This matters when others
  can choose the SVG files: then convert them to PNG or WebP on the server, and
  do not show one many times on a screen, such as in each row of a list.
- All parsed SVG images together have a limit too: 256 MB (96 MB on the web)
  for their patterns and embedded images, with 4 bytes for each pixel, and
  their shapes, and for the part of the drawing that does not depend on their
  size, as much as one SVG may have for a frame. This is what `net_svg`
  counts: the app can use more memory. An app with more than one Flutter
  engine has the limit for each of them. An SVG that is past the limit with
  the others fails in the same way. So not all of many large SVG images may
  show, and one file that was made for it can keep others from showing: those
  that need more than 1 MB, or much time to draw. The others fail only past
  twice the limit.
  - An SVG counts as shown as long as a widget has it, also on a page below
    the current one.
  - A shown SVG and the one that replaces it count together for a moment: when
    its `SvgOptions` change, such as the `currentColor` for a dark theme (for
    all SVG images of the screen at once), after `NetImage.refresh`, and when
    its content was updated on the server (`autoUpdate`). When there is no room
    for both, the new one fails. After a change of the options the
    `errorBuilder` shows, otherwise the old one stays at first. For an SVG
    that needs that much, there are ways around it. To show all of it in one
    color, change the `color` of the `NetImage`: it is not parsed again then.
    Before `NetImage.refresh`, take it off the screen, and show it again
    afterwards. After a change of the options, the `retry` of the
    `errorBuilder` loads the new one, since the old one is gone.
  - Such an SVG does not show by itself once there is room. It is loaded again
    like other images that failed: with the `retry` of the `errorBuilder`,
    with `NetImage.retryAll()`, by a new widget, or when the app returns from
    the background.
  - From a quarter of the memory on, or half of the time to draw, those that
    no widget shows leave the memory, except the newest one. They are parsed
    again when they are shown again.
  - An SVG that a `NetImageProvider` shows counts only until its raster image
    is drawn.
  - Where Flutter draws with Skia instead of Impeller, or on the web with
    Skwasm, its image cache can keep the memory of an SVG that is not shown
    any more. (Skwasm draws an app that was built with
    `flutter build web --wasm`, in the browsers that can run it.) That counts
    too, and at the limit the image cache is emptied, at most once a minute.
    Until it can be emptied again, for up to a minute, more SVG images can
    fail as above, also when no widget shows those before any more.
  - Emptying the image cache does not remove images that a widget shows or
    that are being loaded. The others are read and decoded again when they are
    shown, also those of `precacheImage` and `NetImage.precache`.
- The declarations of a DOCTYPE are not used, and are removed before the
  SVG is parsed. This applies to a DOCTYPE in a comment or in CDATA too,
  so an SVG with one there can fail or lose that text.
- An SVG that is not parsed within 5 seconds, and 2 more for each megabyte
  of its size, fails too, and its parser is ended. To decode its embedded
  images, it has 30 seconds more.
- At most two SVG images are parsed at once: the smallest file of those that
  wait, and the one that has waited longest. So an icon does not wait for large
  files. On the web, files of more than 64 KB are parsed one after the other,
  the smallest one and the one that has waited longest in turn. A compressed
  file counts with its size without compression. An SVG that left the screen is
  parsed too, and the time of each starts with its parsing.
- Except [on the web](#on-the-web), the parser is also ended when the app
  uses 512 MB more memory than before. Something else in the app can have
  taken it, so the SVG is parsed once more, with no other SVG at the same
  time, and fails when that is ended too.
- An SVG that failed is not parsed again for 5 minutes, or for 30 seconds
  when its time was over: the same content fails without that. This applies to
  the last 100 that cannot be parsed, are past a limit for one SVG, or took
  too long to parse. All others are parsed again: one that failed together
  with the others, because of the memory of the app, because its web worker
  did not start, or because its images were not decoded in time.
- Debug builds do not end a parser, and parse an SVG that failed again. On
  the web they work as release builds do.
- The limits refuse many SVG files that take long, or much memory, to draw,
  but not all of them. Show SVG files only from sources that you trust, or
  convert them to PNG or WebP on your server. ["When others can upload SVG
  files"](#when-others-can-upload-svg-files) tells what else helps.
- External references in an SVG, such as `<image href="https://...">`,
  are not loaded, so an SVG never makes requests of its own. Images
  embedded as `data:` URLs are drawn.
- Compressed SVG files (svgz: a gzip body without `Content-Encoding`) are
  shown when the `Content-Type` is `image/svg+xml` or the path of the URL
  ends in `.svgz`. The decompressed body counts toward `maxBytes`: a
  small file that decompresses past it fails to decode, as one does that is
  cut off or that states another size than it has.
- What can be drawn (CSS, filters, text, animation) is what `flutter_svg`
  supports. Some SVG files may not show as in a browser; for those,
  convert them to PNG or WebP on the server. A root element with a
  namespace prefix (`<svg:svg>`) is not supported. An SVG that uses the same
  pattern twice or more, and another pattern too, can be drawn with the wrong
  one of them.
- SVG is parsed in another isolate in profile and release builds, on the
  main isolate in debug builds, and in a [web worker](#on-the-web) on the
  web.

### An SVG that you chose yourself

A correct illustration can be past a limit for layers, or that for what is
drawn in one frame, and still draw well in the size in which your app shows it.
Set `trusted` for that image:

```dart
const picture = NetImage(
  'https://example.com/picture.svg',
  width: 320,
  formatOptions: [SvgOptions(trusted: true)],
);
```

These limits do not apply to it then, nor that for the time to draw all SVG
images together. All others stay: those for parsing, for patterns, embedded
images, gradients and very wide lines, and for the memory of all SVG images. It
is also still cut off at its edges.

**Only an SVG that you, the author of the app, chose can be trusted, and only
where nobody else can replace it.** One that a user uploaded is not, also when
it is on your own server: it can take all of the memory of a device, or keep the
app from responding. Set it for each such image, not for all of them in
`SvgFormat`. It applies to the `thumbnailUrl` of the image too: never give such
an image a `thumbnailUrl` that a user can choose.

An image without it is checked as before, also with the same URL. While it
loads, the drawing of the same URL with the trusted setting can be shown. So use
the setting for every image with that URL, or for none.

### When others can upload SVG files

Convert them to PNG or WebP on your server, and show those: the limits refuse
many SVG files that take long, or much memory, to draw, but not all of them. If
your app has to show the SVG files themselves:

- Refuse large files on your server, by their size without compression.
- Make `maxBytes` small, for example `SvgFormat(maxBytes: 2 * 1024 * 1024)`. A
  file that waits to be parsed is in the memory of the app, and a larger one
  does not wait.
- `maxBytes` is compared after the download, so it does not limit the memory
  that downloads take. A client that counts what it receives does. Add `http`
  and `net_cache` to the dependencies of your app:

```dart
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_svg/net_svg.dart';

// Call it before `runApp`.
void limitImages() {
  const maxBytes = 2 * 1024 * 1024;
  NetImage.configure(
    client: SizeLimitedClient(http.Client(), maxBytes: maxBytes),
    formats: [SvgFormat(maxBytes: maxBytes)],
  );
}

class SizeLimitedClient extends http.BaseClient {
  SizeLimitedClient(this._client, {required this.maxBytes});

  final http.Client _client;
  final int maxBytes;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _client.send(request);
    final isTooLarge = (response.contentLength ?? 0) > maxBytes;
    var received = 0;
    return http.StreamedResponse(
      response.stream.map((chunk) {
        received += chunk.length;
        if (!isTooLarge && received <= maxBytes) return chunk;
        throw NetCacheHttpStatusException(413, uri: request.url);
      }),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _client.close();
}
```

It counts the bytes without compression, and of all images of the app, not only
SVG: choose a size that your photos have too. A compressed SVG (`.svgz`) that
the server redirects to needs the `Content-Type` `image/svg+xml` with it: the
URL after the redirect is not known then. A larger image fails with a
`NetImageHttpStatusException` with the status 413. Do not throw an
`http.ClientException` instead: on the web, `NetImage` takes it for a request
that CORS blocked, and the browser loads and draws the whole image itself.

On a page with many large SVG files, Chromium on Linux took up to 1.0 GB of
memory with this client, and up to 2.8 GB with only a `maxBytes`.

On the web, the browser also draws an image itself when CORS does not allow
reading it. None of these limits apply to it then. When others can choose the
URLs of the images too, turn this off: such an image fails instead.

```dart
NetImage.defaults = const NetImageDefaultsData(
  webFallback: NetImageWebFallback.never,
);
```

### Why an SVG is not shown

The log says that an SVG could not be decoded, but not why. The `cause` of
the exception does, for example that the SVG has too many layers, and what the
largest part of them is for:

```dart
import 'package:flutter/foundation.dart';
import 'package:net_image/net_image.dart';

// Call it before `runApp`.
void logErrors() {
  NetImage.configure(
    onError: (error) {
      // `debugPrint` writes to the log of a release build too.
      if (kDebugMode && error is NetImageDecodeException) {
        debugPrint('${error.cause}');
      }
    },
  );
}
```

When the SVG is the reason, the `cause` is an `SvgFormatException`. An
`SvgWorkerException` is a kind of `SvgFormatException` too, but its reason is
not the SVG: the web worker that parses SVG did not start. So check for
`SvgWorkerException` first (see [On the web](#on-the-web)). Only in debug
builds, the `cause` can also be an `AssertionError`, when an image in the SVG is
damaged, or a `VectorGraphicsDecodeException`, when a gradient has a position
that is infinite or not a number.

When the message says that `net_svg` does not know the format of
`vector_graphics_codec` and `vector_graphics_compiler`, the reason is not the
SVG: the app has newer versions of these packages. Update `net_svg`, or set the
versions that worked before in the `pubspec.yaml` of your app.

The message is for you, not for the users of the app. It can have up to 300
characters of the SVG in it. It is in the error that each `onError` and
`errorBuilder` gets, and in the `error` of the records that `onLog` gets. When
users of the app can choose the SVG files, do not write it to the log of a
release build or send it to a crash service.

## Testing

Test a widget that shows an SVG as one that shows any other image: with the
`FakeNetImage` of `net_image`, whose
[README](https://pub.dev/packages/net_image#testing) has an example. Do not set
a `client` with `NetImage.configure` in such a test, such as the
`SizeLimitedClient` above: it is asked in place of the `FakeNetImage`. An SVG
needs real time too, so let it load with `tester.runAsync`. `NetImage` draws it
with a `CustomPaint`, not with a `RawImage`:

```dart
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/net_svg.dart';

void main() {
  testWidgets('shows the logo', (tester) async {
    const url = 'https://example.com/logo.svg';
    NetImage.configure(formats: [svgFormat]);
    NetImage.debugOverride = FakeNetImage()
      ..image(
        url,
        bytes: utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">'
          '<path d="M0 0h9v9z"/></svg>',
        ),
      );
    addTearDown(() => NetImage.debugOverride = null);
    await tester.pumpWidget(const Center(child: NetImage(url)));
    final picture = find.descendant(
      of: find.byType(NetImage),
      matching: find.byType(CustomPaint),
    );
    for (var i = 0; i < 100 && picture.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(picture, findsOneWidget);
  });
}
```

## On the web

SVG fetched with `http` is drawn like on other platforms. When CORS does
not allow reading an image, `net_image` shows it with an HTML `<img>`
element, and the browser draws the SVG: `color`, `colorBlendMode` and the
other paint arguments do not apply then.

SVG is parsed in a web worker, whose script is an asset of the app:
`assets/packages/net_svg/src/worker/svg_worker.js`, or a name with a hash
after `flutter build web --web-content-hash`. The build puts it there, so
there is nothing to set up. When the worker cannot start, an
SVG is not parsed on the page instead: it fails to decode, and a stored one is
removed and downloaded again. The `cause` of the exception is an
`SvgWorkerException` then. Check these:

- The script is on the server, with the other files of `build/web`.
- A `Content-Security-Policy` of the page allows it. With the assets on the
  same origin, `worker-src 'self'` does. Add it to what the policy has there:
  an app that was built with `--wasm` needs `blob:` for Flutter itself. With
  the assets on another origin (`assetBase`), or with a
  `Cross-Origin-Embedder-Policy` that the server does not send with the
  script too, the script is read with `fetch` and started from a `blob:` URL,
  which needs `worker-src blob:`, the origin of the assets in `connect-src`
  and, for another origin, CORS on its server.
- When the policy has a `trusted-types` list, `net_svg` is in it: the worker
  is started with a policy of this name.
- For SVG files with embedded images, the policy has `blob:` in `img-src`:
  the browser reads their sizes from there.

The limit on the pixels of one SVG's patterns and embedded images is lower
on the web: 6 × 1024 × 1024 instead of 16 × 1024 × 1024, and the limit on all
parsed SVG images together is 96 MB instead of 256 MB. An SVG with a larger
photo in it does not show on the web, though `net_svg` 0.2.0 showed it:

| Embedded image                | On the web |
| ----------------------------- | ---------- |
| 3840 × 2160 pixels (4K)       | fails      |
| 3264 × 2448 pixels (8 MP)     | fails      |
| 2592 × 1944 pixels (5 MP)     | shows      |

Make the photo smaller before you embed it, or show it as JPEG or WebP (with a
`NetImage` of its own, for example), not embedded in an SVG.

The limit of 512 MB for the parser does not exist on the web. A browser does
not tell how much memory a worker uses:
[`measureUserAgentSpecificMemory()`](https://developer.mozilla.org/docs/Web/API/Performance/measureUserAgentSpecificMemory)
estimates it for the whole page, only when the page is cross-origin
isolated, and not in all widely used browsers. The checks before the parsing
and the time limit apply, but an SVG can use much memory until its time is
over. Show SVG files only from sources that you trust, or convert them to
PNG or WebP on your server.

The next SVG after one of more than 1 MB gets a new worker, so that the browser
can free the memory of the one before. For that, the browser reads the script
again. With the usual settings of a server it does so from its cache. When the
server sends `Cache-Control: no-cache` with the script, the browser asks the
server each time, and with `no-store` it downloads the script (about 290 KB)
each time. When no new worker starts, for example without a connection, the one
that is there goes on.

After you update the app on the server, a page that is still open can get the
worker of the new version, or none when its name changed (`flutter build web
--web-content-hash`). It does not use a worker of another version of `net_svg`:
it goes on with the one that it has, or, when it has none, SVG images fail to
decode until the page is loaded again. `needsReload` of the `SvgWorkerException`
is true then. It is also true when the server never had the script, where that
does not help. So load the page again only once, and show an error when it did
not help. After another error of the server, or without a connection, it is
false: the next SVG tries again. So let the server answer 404 for a file that is
gone: some answer 403.

An app has only one `onError`, so this one is in place of that in
["Why an SVG is not shown"](#why-an-svg-is-not-shown), and does both:

```dart
import 'package:flutter/foundation.dart';
import 'package:net_image/net_image.dart';
import 'package:net_svg/net_svg.dart';

import 'reload_none.dart' if (dart.library.js_interop) 'reload_web.dart';

// Call it before `runApp`.
void handleErrors() {
  NetImage.configure(
    onError: (error) {
      if (error is! NetImageDecodeException) return;
      if (kDebugMode) debugPrint('${error.cause}');
      if (error.cause case SvgWorkerException(:final needsReload)) {
        if (needsReload && reloadOnce()) return;
        // Show an error: SVG images may not show.
      }
    },
  );
}
```

The message of the exception is for you: show the users of the app a text of
your own. They lose what they typed when the page is loaded again, so ask them
first if they can have typed something. `reloadOnce` is in two files of your
app. `reload_none.dart`, for other platforms and for `flutter test`, has only
`bool reloadOnce() => false;`. `reload_web.dart` has for example this one. Add
`web` to the dependencies of your app for it:

```dart
import 'package:web/web.dart' as web;

/// Loads the page again. False when that was done before: it did not help.
bool reloadOnce() {
  // For the other images that fail before the page is gone.
  if (_isReloading) return true;
  // With the version of your app: it can be done again after the next update.
  const key = 'reloaded 1.0.0';
  final storage = web.window.sessionStorage;
  if (storage.getItem(key) != null) return false;
  storage.setItem(key, 'true');
  web.window.location.reload();
  return _isReloading = true;
}

var _isReloading = false;
```

The worker has its own copy of the code that parses SVG, compiled with the
versions that `net_svg` was tested with, whatever versions the app has.

A widget test in a browser (`flutter test --platform chrome`) waits for the
worker only in `tester.runAsync`.

## Dependencies

`net_svg` depends on `flutter_svg` 2.6.0 or later, on the packages that it
draws with
([`vector_graphics_compiler`](https://pub.dev/packages/vector_graphics_compiler)
1.3.10 or later and `vector_graphics_codec`), on `crypto` and `web`, and on
`xml` 7.2.0 or later, which depends on `petitparser`.
`vector_graphics_compiler` limits the versions of `xml` too: its version
1.3.10 allows at most 7.2.0.

- An app that needs an older `xml` stays on `net_svg` 0.2.0: `pub get`
  chooses it for `net_svg: ^0.2.0`, and fails for `^0.2.1`.
- An app that needs a newer `xml` has to wait until
  `vector_graphics_compiler` allows it.

`net_image` and `net_cache` do not depend on `flutter_svg` or `xml`.

## Maintenance

The package supports the Flutter versions listed under Requirements and is
tested on stable and beta. Changes are listed in the
[changelog](CHANGELOG.md); versions follow semantic versioning.

## License

MIT
