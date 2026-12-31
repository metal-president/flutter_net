@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/svg_job_web.dart';
import 'package:net_svg/src/svg_needs.dart';
import 'package:net_svg/src/svg_queue.dart';
import 'package:net_svg/src/svg_refusals.dart';
import 'package:net_svg/src/svg_sample.dart';
import 'package:net_svg/src/worker/worker_version.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;
import 'package:web/web.dart' as web;

/// Sets [name] of [object] to [value] until the test ends.
void replace(JSObject object, String name, JSAny value) {
  final before = object.getProperty<JSAny>(name.toJS);
  object[name] = value;
  addTearDown(() => object[name] = before);
}

JSObject get workerPrototype => globalContext
    .getProperty<JSObject>('Worker'.toJS)
    .getProperty('prototype'.toJS);

/// The workers get no SVG, so that they never answer.
void withoutAnswers() => replace(
  workerPrototype,
  'postMessage',
  ((JSAny? message, JSAny? transfer) {}).toJS,
);

/// Calls [onPost] when a worker is to get an SVG. [send] gives a message to
/// it.
void replacePost(
  void Function(
    web.Worker worker,
    JSAny? message,
    void Function(JSAny? message) send,
  )
  onPost,
) {
  final post = workerPrototype.getProperty<JSFunction>('postMessage'.toJS);
  replace(
    workerPrototype,
    'postMessage',
    ((web.Worker worker, JSAny? message, JSAny? _) => onPost(
      worker,
      message,
      (message) => post.callAsFunction(worker, message),
    )).toJSCaptureThis,
  );
}

/// Makes each tick of a timer count as a second, and come at once.
void fastClock() {
  final performance = globalContext.getProperty<JSObject>('performance'.toJS);
  final now = performance.getProperty<JSFunction>('now'.toJS);
  var added = 0;
  replace(
    performance,
    'now',
    (() {
      added += 1000;
      final real = now.callAsFunction(performance)! as JSNumber;
      return (real.toDartDouble + added).toJS;
    }).toJS,
  );
  final setInterval = globalContext.getProperty<JSFunction>('setInterval'.toJS);
  replace(
    globalContext,
    'setInterval',
    ((JSAny run, JSAny? _) => setInterval.callAsFunction(
      globalContext,
      run,
      1.toJS,
    )).toJS,
  );
}

/// Makes timers come a hundred times sooner: all, or those of at most [most].
void fastTimers({Duration? most}) {
  final setTimeout = globalContext.getProperty<JSFunction>('setTimeout'.toJS);
  replace(
    globalContext,
    'setTimeout',
    ((JSAny run, JSNumber? time) {
      final real = time?.toDartDouble ?? 0;
      final isFast = most == null || real <= most.inMilliseconds;
      return setTimeout.callAsFunction(
        globalContext,
        run,
        (isFast ? real / 100 : real).toJS,
      );
    }).toJS,
  );
}

/// Makes the page get what [answer] gives for the script of the worker, or the
/// real one for null, and tells how it asked: `RequestInit.cache`.
List<String> replaceFetch([FutureOr<web.Response>? Function()? answer]) {
  final asked = <String>[];
  final fetch = globalContext.getProperty<JSFunction>('fetch'.toJS);
  replace(
    globalContext,
    'fetch',
    ((JSAny url, web.RequestInit options) {
      asked.add(options.cache);
      if (answer?.call() case final own?) return Future.value(own).toJS;
      return fetch.callAsFunction(globalContext, url)! as JSPromise;
    }).toJS,
  );
  return asked;
}

/// Makes the workers run what [scriptFor] gives for a URL, or not start when it
/// gives null.
void replaceScripts(String? Function(String url) scriptFor) {
  final handler = JSObject()
    ..['construct'] = ((JSFunction worker, JSArray<JSAny> arguments) {
      final url = globalContext
          .callMethod<JSString>('String'.toJS, arguments.toDart.first)
          .toDart;
      final script = scriptFor(url);
      if (script == null) throw StateError('not allowed');
      return worker.callAsConstructor<JSObject>(script.toJS);
    }).toJS;
  replace(
    globalContext,
    'Worker',
    globalContext
        .getProperty<JSFunction>('Proxy'.toJS)
        .callAsConstructor<JSObject>(
          globalContext.getProperty<JSFunction>('Worker'.toJS),
          handler,
        ),
  );
}

String scriptOf(String code) =>
    web.URL.createObjectURL(web.Blob([code.toJS].toJS));

/// The script of a worker of another version: it does not understand the page,
/// and the page does not understand it.
final String anotherVersion = scriptOf(
  "onmessage = () => postMessage('not for this page');"
  "postMessage('0.0.9'); postMessage('ready');",
);

Matcher failsWith(String message) => throwsA(
  isA<SvgFormatException>().having(
    (e) => e.message,
    'message',
    contains(message),
  ),
);

/// Takes until [isAdded] to remember one, as in a page that is hidden.
class _SlowRefusals extends SvgRefusals {
  final isAdding = Completer<void>();
  final isAdded = Completer<void>();

  @override
  Future<void> add(
    Uint8List bytes,
    SvgTheme theme,
    String message,
    Duration time, {
    bool isTrusted = false,
  }) {
    isAdding.complete();
    return isAdded.future;
  }
}

void main() {
  tearDown(() {
    debugSvgTime = null;
    svgRefusals = SvgRefusals();
  });

  test('without the worker, an SVG is not parsed on the page', () async {
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    final worker = debugSvgWorker;
    SvgJob.debugReset();
    debugSvgWorker = 'packages/net_svg/none.js';
    addTearDown(() => debugSvgWorker = worker);
    for (var i = 0; i < 3; i++) {
      await expectLater(
        svgFormat.parse(icon),
        throwsA(
          isA<SvgFormatException>().having(
            (e) => e.message,
            'message',
            contains('See "On the web" in the README of net_svg'),
          ),
        ),
      );
    }
    // The next one tries again.
    debugSvgWorker = worker;
    (await svgFormat.parse(icon)).dispose();
  });

  test('the worker of an SVG that takes too long is ended', () async {
    withoutAnswers();
    final terminate = workerPrototype.getProperty<JSFunction>('terminate'.toJS);
    var ended = 0;
    replace(
      workerPrototype,
      'terminate',
      ((JSObject worker) {
        ended++;
        terminate.callAsFunction(worker);
      }).toJSCaptureThis,
    );
    debugSvgTime = Duration.zero;
    await expectLater(
      svgFormat.parse(utf8.encode('<svg id="late"/>')),
      failsWith('was not parsed in'),
    );
    expect(ended, 1);
  });

  test('a worker that dies while it parses is ended', () async {
    var isFirst = true;
    replacePost((_, message, send) {
      // A worker fails on a message that it cannot read.
      send(isFirst ? JSArray<JSAny>() : message);
      isFirst = false;
    });
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    await expectLater(
      svgFormat.parse(icon),
      failsWith('The parser of the SVG ended'),
    );
    // It is not remembered.
    (await svgFormat.parse(icon)).dispose();
  });

  test('an answer that comes after the time was over is ignored', () async {
    web.Worker? ended;
    replacePost((worker, message, send) {
      // The first one gets nothing, so that it takes too long.
      if (ended == null) {
        ended = worker;
      } else {
        send(message);
      }
    });
    debugSvgTime = Duration.zero;
    await expectLater(
      svgFormat.parse(utf8.encode('<svg id="slow"/>')),
      failsWith('was not parsed in'),
    );
    debugSvgTime = null;
    // As one that was on its way when the worker was ended.
    ended!.dispatchEvent(
      web.MessageEvent('message', web.MessageEventInit(data: 'late'.toJS)),
    );
    // The next SVG does not go to that worker.
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    (await svgFormat.parse(icon)).dispose();
  });

  test('the compiled sample is what the worker makes of it', () async {
    final job = await SvgJob.start(
      utf8.encode(sampleSvg),
      const SvgTheme(),
      (_) {},
    );
    expect(base64.encode((await job.result)!.bytes), compiledSample);
  });

  test('a worker is used again after an SVG that failed', () async {
    final workers = <web.Worker>[];
    replacePost((worker, message, send) {
      workers.add(worker);
      send(message);
    });
    await expectLater(
      svgFormat.parse(utf8.encode('<svg><path')),
      failsWith('cannot be parsed'),
    );
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    (await svgFormat.parse(icon)).dispose();
    expect(workers, hasLength(2));
    expect(workers.last.strictEquals(workers.first).toDart, isTrue);
  });

  group('after a large SVG', () {
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    final large = Uint8List(1024 * 1024 + 1)
      ..fillRange(0, 1024 * 1024 + 1, 0x20)
      ..setAll(0, icon);

    /// The workers that got an SVG, those of them that were ended, and how many
    /// did not start.
    late List<web.Worker> workers;
    late List<web.Worker> ended;
    late int failed;

    /// The small SVG waits for it, in its worker.
    Future<void>? held;

    bool isSame(web.Worker a, web.Worker b) => a.strictEquals(b).toDart;

    setUp(() {
      SvgJob.debugReset();
      addTearDown(SvgJob.debugReset);
      workers = [];
      ended = [];
      failed = 0;
      held = null;
      replacePost((worker, message, send) async {
        workers.add(worker);
        final bytes = (message! as JSArray<JSArrayBuffer>).toDart.first;
        if (bytes.toDart.lengthInBytes < large.length) await held;
        send(message);
      });
      final terminate = workerPrototype.getProperty<JSFunction>(
        'terminate'.toJS,
      );
      replace(
        workerPrototype,
        'terminate',
        ((web.Worker worker) {
          if (workers.any((other) => isSame(other, worker))) {
            ended.add(worker);
          } else {
            failed++;
          }
          terminate.callAsFunction(worker);
        }).toJSCaptureThis,
      );
    });

    Future<void> parse(List<Uint8List> svgs) async {
      for (final svg in svgs) {
        (await svgFormat.parse(svg)).dispose();
      }
    }

    test('its worker is replaced', () async {
      await parse([icon, large]);
      expect(ended, isEmpty);
      expect(isSame(workers[0], workers[1]), isTrue);
      await parse([icon]);
      expect(ended, hasLength(1));
      expect(isSame(ended.single, workers[1]), isTrue);
      expect(isSame(workers[1], workers[2]), isFalse);
      await parse([icon]);
      expect(isSame(workers[2], workers[3]), isTrue);
      expect(ended, hasLength(1));
    });

    test('its worker is replaced also when another one waits', () async {
      // The other one is done later: it is the last one to wait.
      final first = held = parse([large]);
      await Future.wait([
        first,
        parse([icon]),
      ]);
      expect(isSame(workers[0], workers[1]), isFalse);
      expect(ended, isEmpty);
      // One is replaced, and the other one is used again.
      await parse([icon, icon]);
      expect(ended, hasLength(1));
    });

    test('its worker is replaced also when it failed', () async {
      final broken = Uint8List.fromList(large)
        ..fillRange(0, icon.length, 0x20)
        ..setAll(0, utf8.encode('<svg><path'));
      await expectLater(svgFormat.parse(broken), failsWith('cannot be parsed'));
      await parse([icon]);
      expect(workers, hasLength(2));
      expect(isSame(workers[0], workers[1]), isFalse);
      expect(isSame(ended.single, workers[0]), isTrue);
    });

    test('its worker is kept when another one takes long to start', () async {
      await parse([large]);
      // With `flutter test --wasm`, the first one was refused at the URL of the
      // package, and came from a blob. Only the late one counts here.
      failed = 0;
      // The time for it is 5 seconds, 100 times faster here. The time to load it
      // is still 30 seconds: this test must not end before the late one.
      fastTimers(most: const Duration(seconds: 5));
      final late = scriptOf(
        "setTimeout(() => postMessage('$workerVersion'), 150)",
      );
      replaceScripts((_) => late);
      await parse([icon]);
      expect(isSame(workers[0], workers[1]), isTrue);
      expect(ended, isEmpty);
      // That one is ended once it starts.
      while (failed == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    });

    for (final (name, script) in [
      ('starts', () => null),
      ('of this version is there', () => anotherVersion),
    ]) {
      test('its worker is kept when no other one $name', () async {
        await parse([large]);
        replaceScripts((_) => script());
        failed = 0;
        await parse([icon, icon]);
        final tried = failed;
        // Tried again only after the next large one.
        await parse([large, icon, icon]);
        expect(failed, 2 * tried);
        for (final other in workers) {
          expect(isSame(other, workers.first), isTrue);
        }
        expect(ended, isEmpty);
      });
    }
  });

  web.Response html() => web.Response(
    '<!DOCTYPE html>'.toJS,
    web.ResponseInit(
      headers:
          {'content-type': 'text/html; charset=utf-8'}.jsify()!
              as web.HeadersInit,
    ),
  );
  web.Response offline() => web.Response.error();
  web.Response Function() status(int code) =>
      () => web.Response(null, web.ResponseInit(status: code));
  for (final (name, script, answer, needsReload) in [
    ('a worker of another version', (_) => anotherVersion, null, true),
    // A policy with `worker-src 'self'`.
    (
      'a worker of another version, and none from a blob',
      (String url) => url.startsWith('blob:') ? null : anotherVersion,
      null,
      true,
    ),
    (
      'a worker of another version, and none on the server',
      (_) => anotherVersion,
      status(404),
      true,
    ),
    // With `flutter build web --web-content-hash`, after an update.
    ('no script on the server', (_) => null, status(404), true),
    ('no script on the server any more', (_) => null, status(410), true),
    ('a page of the server in place of the script', (_) => null, html, true),
    ('no worker', (_) => null, null, false),
    // These can be over the next time.
    ('an error of the server', (_) => null, status(503), false),
    ('too many requests', (_) => null, status(429), false),
    ('no connection', (_) => null, offline, false),
    (
      'a worker of another version, and an error of the server after it',
      (_) => anotherVersion,
      status(503),
      false,
    ),
    (
      'a worker of another version, and no connection after it',
      (_) => anotherVersion,
      offline,
      false,
    ),
  ]) {
    test('with $name, no SVG shows, and the error says so', () async {
      SvgJob.debugReset();
      addTearDown(SvgJob.debugReset);
      var isThere = false;
      final fetch = globalContext.getProperty<JSFunction>('fetch'.toJS);
      if (answer != null) replaceFetch(answer);
      replaceScripts((url) => isThere ? url : script(url));
      var posts = 0;
      replacePost((_, message, send) {
        posts++;
        send(message);
      });
      final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
      for (var i = 0; i < 2; i++) {
        await expectLater(
          svgFormat.parse(icon),
          throwsA(
            isA<SvgWorkerException>()
                .having((e) => e.needsReload, 'needsReload', needsReload)
                .having((e) => '$e', 'text', contains('did not start')),
          ),
        );
      }
      expect(posts, 0);
      // It is not remembered.
      isThere = true;
      globalContext['fetch'] = fetch;
      (await svgFormat.parse(icon)).dispose();
      expect(posts, 1);
    });
  }

  // The browser can have it from when the server was updated.
  test(
    'the script of another version is read again, not from the cache',
    () async {
      SvgJob.debugReset();
      addTearDown(SvgJob.debugReset);
      final asked = replaceFetch();
      final urls = <String>[];
      replaceScripts((url) {
        urls.add(url);
        return urls.length == 1 ? anotherVersion : url;
      });
      final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
      (await svgFormat.parse(icon)).dispose();
      expect(asked, ['reload']);
      expect(urls[0], contains('svg_worker.js?v='));
      expect(urls[1], urls[0]);
    },
  );

  for (final (name, helps) in [('that helps', true), ('it does not', false)]) {
    test('it is read again only once for all SVG files: $name', () async {
      SvgJob.debugReset();
      addTearDown(SvgJob.debugReset);
      final asked = replaceFetch();
      var started = 0;
      // Two are parsed at the same time.
      replaceScripts((url) {
        // The page of a test with `--wasm` cannot start it from its URL.
        if (url.startsWith('blob:')) return url;
        return ++started > 2 && helps ? url : anotherVersion;
      });
      final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
      Future<void> parse() => helps
          ? svgFormat.parse(icon).then((image) => image.dispose())
          : expectLater(
              svgFormat.parse(icon),
              throwsA(
                isA<SvgWorkerException>().having(
                  (e) => e.needsReload,
                  'needsReload',
                  isTrue,
                ),
              ),
            );
      await [parse(), parse()].wait;
      expect(started, 4);
      expect(asked, ['reload']);
      await parse();
      expect(started, helps ? 4 : 6);
      expect(asked, ['reload']);
    });
  }

  for (final (name, answer) in [
    ('an error of the server', status(503)),
    ('no connection', offline),
  ]) {
    for (final hasOther in [false, true]) {
      test('after $name, the next SVG asks the server again'
          '${hasOther ? ' for this version' : ''}', () async {
        SvgJob.debugReset();
        addTearDown(SvgJob.debugReset);
        var answers = 0;
        final asked = replaceFetch(() => ++answers == 1 ? answer() : null);
        // What the browser has for the URL is another one after the server
        // answered.
        replaceScripts((url) {
          if (url.startsWith('blob:') || answers > 1) return url;
          return hasOther ? anotherVersion : null;
        });
        final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
        await expectLater(
          svgFormat.parse(icon),
          throwsA(
            isA<SvgWorkerException>().having(
              (e) => e.needsReload,
              'needsReload',
              isFalse,
            ),
          ),
        );
        for (var i = 0; i < 2; i++) {
          (await svgFormat.parse(icon)).dispose();
        }
        expect(asked, hasLength(2));
        expect(asked.toSet(), {hasOther ? 'reload' : 'default'});
      });
    }
  }

  for (final (name, answer) in <(String, FutureOr<web.Response> Function())>[
    ('never answers', () => Completer<web.Response>().future),
    ('never ends its answer', () => web.Response(web.ReadableStream())),
  ]) {
    test('a server that $name keeps no place', () async {
      SvgJob.debugReset();
      addTearDown(SvgJob.debugReset);
      fastTimers();
      final asked = replaceFetch(answer);
      replaceScripts((_) => null);
      final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
      await expectLater(
        svgFormat.parse(icon),
        throwsA(isA<SvgWorkerException>()),
      );
      expect(asked, hasLength(1));
      expect(debugFreePlaces, 2);
    });
  }

  test('a worker that dies while it waits is not used again', () async {
    SvgJob.debugReset();
    addTearDown(SvgJob.debugReset);
    final workers = <web.Worker>[];
    replacePost((worker, message, send) {
      workers.add(worker);
      send(message);
    });
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    (await svgFormat.parse(icon)).dispose();
    workers.first.dispatchEvent(web.Event('error'));
    (await svgFormat.parse(icon)).dispose();
    expect(workers, hasLength(2));
    expect(workers.last.strictEquals(workers.first).toDart, isFalse);
  });

  test('a worker that never says that it runs is ended after 30 s', () async {
    SvgJob.debugReset();
    addTearDown(SvgJob.debugReset);
    fastTimers();
    final silent = scriptOf('onmessage = () => {};');
    final terminate = workerPrototype.getProperty<JSFunction>('terminate'.toJS);
    var ended = 0;
    replace(
      workerPrototype,
      'terminate',
      ((JSObject worker) {
        ended++;
        terminate.callAsFunction(worker);
      }).toJSCaptureThis,
    );
    var isSilent = true;
    replaceScripts((url) => isSilent ? silent : url);
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    await expectLater(
      svgFormat.parse(icon),
      throwsA(isA<SvgWorkerException>()),
    );
    // That from its URL, and that from a blob.
    expect(ended, 2);
    expect(debugFreePlaces, 2);
    isSilent = false;
    (await svgFormat.parse(icon)).dispose();
  });

  test('the time of an SVG that failed does not end the next one', () async {
    SvgJob.debugReset();
    addTearDown(SvgJob.debugReset);
    final refusals = svgRefusals = _SlowRefusals();
    debugSvgTime = const Duration(seconds: 1);
    final broken = expectLater(
      svgFormat.parse(utf8.encode('<svg><path')),
      failsWith('cannot be parsed'),
    );
    await refusals.isAdding.future;
    debugSvgTime = null;
    // The next one is in the worker while the time of the first one is over.
    replacePost((_, message, send) {
      Timer(const Duration(milliseconds: 1500), () => send(message));
    });
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    (await svgFormat.parse(icon)).dispose();
    refusals.isAdded.complete();
    await broken;
  });

  test(
    'a worker that does not start from its URL starts from a blob',
    () async {
      // The next SVG needs a new worker, and the one after this test too.
      SvgJob.debugReset();
      addTearDown(SvgJob.debugReset);
      final urls = <String>[];
      replaceScripts((url) {
        urls.add(url);
        return url.startsWith('blob:') ? url : null;
      });
      final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
      (await svgFormat.parse(icon)).dispose();
      expect(urls, [contains('svg_worker.js?v='), startsWith('blob:')]);
    },
  );

  // Only the clock of a browser can be replaced: the VM would have to wait.
  test('an SVG has 5 seconds, and 2 more for each megabyte', () async {
    withoutAnswers();
    fastClock();
    for (final (megabytes, seconds) in [(0, 5), (1, 7)]) {
      await expectLater(
        // Nothing reads the bytes: only how many there are counts.
        svgFormat.parse(Uint8List(megabytes * 1024 * 1024 + 1)),
        failsWith('was not parsed in $seconds s'),
        reason: '$megabytes MB',
      );
    }
  });

  test('the images in an SVG have 30 seconds to be decoded', () async {
    fastClock();
    // The time to parse is over fast too with this clock.
    debugSvgTime = const Duration(days: 1);
    final icon = utf8.encode(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"/>',
    );
    final share = SvgShare(icon.length);
    addTearDown(share.end);
    await expectLater(
      parseSvgAway(icon, const SvgTheme(), share, (_) {
        return Completer<Never>().future;
      }),
      failsWith('were not decoded in 30 s'),
    );
  });

  // The codec of a debug build refuses one more. That of the worker does not.
  // Texts are past another limit before that.
  group('an SVG has 65,535 different', () {
    String color(int i) => '#${i.toRadixString(16).padLeft(6, '0')}';
    for (final (name, element) in <(String, String Function(int i))>[
      ('shapes', (i) => '<path d="M$i 0h1"/>'),
      ('fills', (i) => '<path d="M0 0h1" fill="${color(i)}"/>'),
      ('lines', (i) => '<path d="M0 0h1" fill="none" stroke="${color(i)}"/>'),
    ]) {
      test('$name, but not one more', () async {
        Future<void> parse(int count) async {
          final elements = [for (var i = 0; i < count; i++) element(i)].join();
          final image = await svgFormat.parse(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">'
              '$elements</svg>',
            ),
            options: const [SvgOptions(trusted: true)],
          );
          image.dispose();
        }

        await parse(65535);
        await expectLater(
          parse(65536),
          failsWith('too many shapes, colors or texts'),
        );
      });
    }
  });

  // The parser of a debug build refuses these. That of the worker does not.
  group('from a file, a gradient whose colors are not found is refused', () {
    const stop = '<stop stop-color="red"/>';
    for (final kind in ['linearGradient', 'radialGradient']) {
      String gradient(
        String id, {
        String to = '',
        String content = '',
        bool hasEnd = true,
      }) {
        final start = '<$kind id="$id" href="#$to"';
        return hasEnd ? '$start>$content</$kind>' : '$start/>';
      }

      Future<void> check(String gradients, {bool isTrusted = false}) async {
        final image = await svgFormat.parse(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">'
            '$gradients<path fill="url(#a)" d="M0 0h9v9z"/></svg>',
          ),
          options: [SvgOptions(trusted: isTrusted)],
        );
        image.dispose();
      }

      for (final hasEnd in [true, false]) {
        String to(String id, [String other = '']) =>
            gradient(id, to: other, hasEnd: hasEnd);
        for (final (name, gradients) in [
          ('without a stop', to('a')),
          ('with a reference to nothing', to('a', 'none')),
          ('with a reference to one without', to('b') + to('a', 'b')),
          ('with several', to('c') + to('b', 'c') + to('a', 'b')),
          ('with references in a circle', to('b', 'a') + to('a', 'b')),
        ]) {
          for (final isTrusted in [false, true]) {
            test('$name: $kind${hasEnd ? '' : ' without an end tag'}'
                '${isTrusted ? ', trusted' : ''}', () async {
              await expectLater(
                check(gradients, isTrusted: isTrusted),
                // Those without an end tag have no list of colors.
                failsWith(hasEnd ? 'colors are not found' : 'cannot be parsed'),
              );
            });
          }
        }
      }
      test('with a reference that is not read: $kind', () async {
        await expectLater(
          check(gradient('b', content: stop) + gradient('a', to: 'b')),
          failsWith('colors are not found'),
        );
      });
      test('but not one whose colors are found: $kind', () async {
        String to(String id, String other) =>
            gradient(id, to: other, hasEnd: false);
        for (final gradients in [
          gradient('a', content: stop),
          gradient('b', content: stop) + to('a', 'b'),
          to('a', 'b') + gradient('b', content: stop),
          gradient('c', content: stop) + to('b', 'c') + to('a', 'b'),
        ]) {
          await check(gradients);
        }
      });
    }
  });
}
