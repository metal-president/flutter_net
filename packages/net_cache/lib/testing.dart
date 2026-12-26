/// Test helpers for code that uses `net_cache`: a controllable clock, a
/// fake network, a cipher for tests of encrypting stores, and conformance
/// checks for custom stores.
///
/// ```dart
/// final clock = FakeClock(DateTime.utc(2026));
/// final network = FakeNetwork()
///   ..on('https://example.com/a', (request) => FakeResponse(200,
///       body: 'hello', headers: {'cache-control': 'max-age=60'}));
/// final cache = NetCache(client: network, clock: clock.now);
/// ```
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'src/keys.dart';
import 'src/slices.dart' as slices;

export 'src/fake_clock.dart' show FakeClock;
export 'src/insecure_test_cipher.dart' show InsecureTestCipher;
export 'src/memory_store.dart' show MemoryStore;
export 'src/store_conformance.dart'
    show
        StoreConformanceFailure,
        StoreConformanceReport,
        StoreConformanceSkip,
        checkStoreConformance;

/// Makes every cache of this isolate do its work without timers, for
/// tests with a fake clock (widget tests, `package:fake_async`).
///
/// A cache does long work in slices, and returns to the event loop
/// between them on timers of zero duration, so that an app goes on
/// drawing: when it stores 512 KB or more of a body that came at once, and
/// each time a slice that removes, evicts or lists entries has lasted half
/// a millisecond (as a rule with many entries, and now and then with a
/// few, when the machine is slow at that moment). A fake clock runs no timer
/// until the test elapses time, so that work would wait, and a timer left
/// at the end fails a widget test. After this call the same work is done
/// in the same order with no timer (the microtasks still run between the
/// slices), and the same is stored and reported.
///
/// Call it in `setUp`, and [runCacheWorkWithTimers] in `tearDown`:
///
/// ```dart
/// setUp(runCacheWorkWithoutTimers);
/// tearDown(runCacheWorkWithTimers);
/// ```
///
/// For tests only: an app that called it would hold up its frames.
void runCacheWorkWithoutTimers() => slices.debugWorkWithoutTimers = true;

/// Undoes [runCacheWorkWithoutTimers]: the caches do their work in slices
/// on timers again, as in an app.
void runCacheWorkWithTimers() => slices.debugWorkWithoutTimers = false;

/// Answers a request of a [FakeNetwork].
typedef FakeHandler = FutureOr<FakeResponse> Function(http.BaseRequest request);

/// A response of a [FakeNetwork].
class FakeResponse {
  /// Creates a response. [body] is a [String] (encoded as UTF-8), a
  /// `List<int>`, or a `Stream<List<int>>` for a body that arrives in
  /// parts of your choice. A string or a list arrives as from a network,
  /// in parts of 64 KB at most; a list is copied for each response, so
  /// that a test can change it or use it again afterwards. The lists of a
  /// stream are passed on as they are: do not change them once they are
  /// sent (a cache may still be writing them when the response ends), as
  /// an `http.Client` must not.
  FakeResponse(
    this.statusCode, {
    Object? body,
    Map<String, String>? headers,
    this.reasonPhrase,
    this.contentLength,
  }) : body = body ?? const <int>[],
       headers = {
         for (final MapEntry(:key, :value) in (headers ?? {}).entries)
           key.toLowerCase(): value,
       };

  /// A 200 response with [body].
  factory FakeResponse.ok(Object body, {Map<String, String>? headers}) =>
      FakeResponse(200, body: body, headers: headers);

  /// The status code.
  final int statusCode;

  /// The body.
  final Object body;

  /// The headers (lower-case names).
  final Map<String, String> headers;

  /// The reason phrase.
  final String? reasonPhrase;

  /// The declared content length, if different from the body length (to
  /// simulate a truncated body).
  final int? contentLength;
}

/// An `http.Client` that answers requests with handlers instead of the
/// network. It records requests, can be switched [offline], and honors the
/// abort triggers of `http.Abortable` requests.
class FakeNetwork extends http.BaseClient {
  /// Creates a fake network. `fallback` answers requests for URLs without
  /// a handler; by default they get 404.
  FakeNetwork({this._fallback});

  final _handlers = <String, FakeHandler>{};
  final FakeHandler? _fallback;

  /// The requests received, in order.
  final List<http.BaseRequest> requests = [];

  /// When true, every request fails with a `ClientException` as if the
  /// host could not be reached.
  bool offline = false;

  /// A delay before each response.
  Duration latency = Duration.zero;

  bool _closed = false;

  /// Whether [close] was called.
  bool get isClosed => _closed;

  /// Answers requests for [url] (a [String] or [Uri]) with [handler].
  void on(Object url, FakeHandler handler) {
    _handlers[_key(url)] = handler;
  }

  /// Answers requests for [url] with [response] every time.
  void respond(Object url, FakeResponse Function() response) =>
      on(url, (_) => response());

  /// Removes the handler of [url].
  void remove(Object url) => _handlers.remove(_key(url));

  /// The number of requests received for [url], or for all URLs.
  int count([Object? url]) => url == null
      ? requests.length
      : requests.where((r) => normalizeUrl(r.url) == _key(url)).length;

  /// The last request received for [url], or the last one of all.
  http.BaseRequest? last([Object? url]) {
    for (final request in requests.reversed) {
      if (url == null || normalizeUrl(request.url) == _key(url)) {
        return request;
      }
    }
    return null;
  }

  String _key(Object url) =>
      normalizeUrl(url is Uri ? url : Uri.parse(url.toString()));

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed) throw http.ClientException('Client is closed', request.url);
    requests.add(request);
    final trigger = request is http.Abortable ? request.abortTrigger : null;
    var aborted = false;
    unawaited(trigger?.then((_) => aborted = true));
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    if (aborted) throw http.RequestAbortedException(request.url);
    if (offline) {
      throw http.ClientException('Failed host lookup', request.url);
    }
    final handler = _handlers[normalizeUrl(request.url)] ?? _fallback;
    final FakeResponse response;
    final pending = handler == null
        ? Future.value(FakeResponse(404, reasonPhrase: 'Not Found'))
        : Future.sync(() => handler(request));
    if (trigger == null) {
      response = await pending;
    } else {
      final completer = Completer<FakeResponse>();
      unawaited(
        pending.then(
          (value) {
            if (!completer.isCompleted) completer.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            if (!completer.isCompleted) completer.completeError(error, stack);
          },
        ),
      );
      unawaited(
        trigger.then((_) {
          if (!completer.isCompleted) {
            completer.completeError(http.RequestAbortedException(request.url));
          }
        }),
      );
      response = await completer.future;
    }
    final Stream<List<int>> source = switch (response.body) {
      final String text => _inParts(utf8.encode(text)),
      // A copy for this response: a test may use its list again, or change
      // it, once the response ended, while the cache still writes the body.
      final List<int> bytes => _inParts(Uint8List.fromList(bytes)),
      final Stream<List<int>> stream => stream,
      final other => throw ArgumentError.value(other, 'body'),
    };
    final length =
        response.contentLength ??
        switch (response.body) {
          final String text => utf8.encode(text).length,
          final List<int> bytes => bytes.length,
          _ => null,
        };
    final stream = trigger == null
        ? source
        : _abortable(source, trigger, request.url);
    return http.StreamedResponse(
      stream,
      response.statusCode,
      contentLength: length,
      request: request,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _closed = true;
}

/// [data], which is the response's own, in parts of 64 KB at most, as a
/// body comes from a network. A cache stores such a body as it arrives;
/// one of 512 KB or more in a single part is stored in slices on timers,
/// which a test with a fake clock would have to run (see the README).
Stream<List<int>> _inParts(Uint8List data) {
  const size = 64 * 1024;
  if (data.length <= size) return Stream.value(data);
  return Stream.fromIterable([
    for (var start = 0; start < data.length; start += size)
      Uint8List.sublistView(data, start, min(start + size, data.length)),
  ]);
}

Stream<List<int>> _abortable(
  Stream<List<int>> source,
  Future<void> trigger,
  Uri url,
) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  var done = false;
  controller = StreamController<List<int>>(
    onListen: () {
      subscription = source.listen(
        controller.add,
        onError: controller.addError,
        onDone: () {
          done = true;
          unawaited(controller.close());
        },
      );
      unawaited(
        trigger.then((_) {
          if (done) return;
          done = true;
          unawaited(subscription?.cancel());
          controller.addError(http.RequestAbortedException(url));
          unawaited(controller.close());
        }),
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    // The cancel future of the source is not returned: it may belong to the
    // root zone, which would delay events in a fake-time zone.
    onCancel: () => subscription?.cancel().ignore(),
  );
  return controller.stream;
}
