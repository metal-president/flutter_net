import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'byte_range.dart';
import 'cache_control.dart';
import 'errors.dart';
import 'http_date.dart';

/// When and how often a failed request is sent again.
///
/// Only network errors, timeouts and the statuses 408, 429, 500, 502, 503
/// and 504 are retried, and only for requests that can be sent again
/// safely (GET, HEAD, OPTIONS, PUT and DELETE with a body that can be
/// replayed). A `Retry-After` header on 429 and 503 is followed; when it
/// asks for a longer wait than [maxDelay], the response is returned
/// instead.
@immutable
final class RetryOptions {
  /// Creates retry options. [maxRetries] is 0 by default (no retries).
  const RetryOptions({
    this.maxRetries = 0,
    this.baseDelay = const Duration(milliseconds: 500),
    this.maxDelay = const Duration(seconds: 30),
    this.retryPutAndDelete = false,
    this.retryWithIdempotencyKey = false,
  }) : assert(maxRetries >= 0, 'maxRetries must not be negative');

  /// No retries.
  static const RetryOptions none = RetryOptions();

  /// How many times a request is sent again after the first attempt.
  ///
  /// GET, HEAD and OPTIONS are retried. Other methods are retried only as
  /// [retryPutAndDelete] and [retryWithIdempotencyKey] allow, and a request
  /// whose body is a stream (which cannot be sent again) never is.
  final int maxRetries;

  /// The wait before the first retry. Each retry doubles it, with random
  /// jitter of ±50 %.
  final Duration baseDelay;

  /// The longest wait before a retry.
  final Duration maxDelay;

  /// Whether PUT and DELETE are retried. They are idempotent, but a retry
  /// can overwrite another change made meanwhile, and a second DELETE can
  /// get a 404 although the first one succeeded. False by default.
  final bool retryPutAndDelete;

  /// Whether POST and PATCH requests with an `Idempotency-Key` header are
  /// retried. Without the header they never are, because a retry could
  /// apply the change twice. False by default.
  final bool retryWithIdempotencyKey;

  /// Returns a copy with the given fields replaced.
  RetryOptions copyWith({
    int? maxRetries,
    Duration? baseDelay,
    Duration? maxDelay,
    bool? retryPutAndDelete,
    bool? retryWithIdempotencyKey,
  }) => RetryOptions(
    maxRetries: maxRetries ?? this.maxRetries,
    baseDelay: baseDelay ?? this.baseDelay,
    maxDelay: maxDelay ?? this.maxDelay,
    retryPutAndDelete: retryPutAndDelete ?? this.retryPutAndDelete,
    retryWithIdempotencyKey:
        retryWithIdempotencyKey ?? this.retryWithIdempotencyKey,
  );
}

/// Statuses that are retried.
@internal
const retryableStatuses = {408, 429, 500, 502, 503, 504};

/// Limits how many requests run at the same time, per host and in total.
/// Waiting requests start in the order they arrived; a waiting request whose
/// abort trigger completes is removed without being sent.
@internal
final class ConcurrencyLimiter {
  ConcurrencyLimiter({required this.maxPerHost, required this.maxTotal})
    : assert(maxPerHost > 0 && maxTotal > 0, 'limits must be positive');

  final int maxPerHost;
  final int maxTotal;

  int _active = 0;
  final _perHost = <String, int>{};
  final _queue = Queue<_Waiter>();
  final _lowQueue = Queue<_Waiter>();

  /// The number of requests running.
  int get active => _active;

  /// The number of requests waiting.
  int get waiting => _queue.length + _lowQueue.length;

  bool _hasRoom(String host) =>
      _active < maxTotal && (_perHost[host] ?? 0) < maxPerHost;

  /// Waits for a slot for [host]. Throws [NetCacheCancelledException] if
  /// [abort] completes first. A [low] priority request (a prefetch or a
  /// background revalidation) gets a slot only when no other request
  /// waits for it.
  ///
  /// When [promote] completes while a low priority request waits, it waits
  /// as a normal request from then on.
  Future<LimiterSlot> acquire(
    String host,
    Future<void>? abort, {
    bool low = false,
    Future<void>? promote,
  }) {
    // Waiters for other hosts wait only because their host is full, so a
    // request for a host with room and no waiters of its own goes first.
    bool waits(_Waiter w) => w.host == host;
    if (_hasRoom(host) &&
        !_queue.any(waits) &&
        !(low && _lowQueue.any(waits))) {
      return Future.value(_take(host));
    }
    final waiter = _Waiter(host);
    (low ? _lowQueue : _queue).add(waiter);
    abort?.whenComplete(() {
      if (!waiter.completer.isCompleted &&
          (_queue.remove(waiter) || _lowQueue.remove(waiter))) {
        waiter.completer.completeError(NetCacheCancelledException());
      }
    });
    if (low) {
      promote?.whenComplete(() {
        if (!waiter.completer.isCompleted && _lowQueue.remove(waiter)) {
          _queue.add(waiter);
          _pump();
        }
      }).ignore();
    }
    return waiter.completer.future;
  }

  /// Fails every waiting request with [error].
  void failWaiting(Object error) {
    for (final queue in [_queue, _lowQueue]) {
      while (queue.isNotEmpty) {
        final waiter = queue.removeFirst();
        if (!waiter.completer.isCompleted) {
          waiter.completer.completeError(error);
        }
      }
    }
  }

  LimiterSlot _take(String host) {
    _active++;
    _perHost[host] = (_perHost[host] ?? 0) + 1;
    return LimiterSlot._(this, host);
  }

  void _release(String host) {
    _active--;
    final count = (_perHost[host] ?? 1) - 1;
    if (count <= 0) {
      _perHost.remove(host);
    } else {
      _perHost[host] = count;
    }
    _pump();
  }

  void _pump() {
    for (final queue in [_queue, _lowQueue]) {
      for (final waiter in queue.toList()) {
        if (_active >= maxTotal) return;
        if (_hasRoom(waiter.host) &&
            (identical(queue, _queue) ||
                !_queue.any((w) => w.host == waiter.host))) {
          queue.remove(waiter);
          waiter.completer.complete(_take(waiter.host));
        }
      }
    }
  }
}

final class _Waiter {
  _Waiter(this.host);

  final String host;
  final completer = Completer<LimiterSlot>();
}

/// A running request's place in a [ConcurrencyLimiter].
@internal
final class LimiterSlot {
  LimiterSlot._(this._limiter, this._host);

  final ConcurrencyLimiter _limiter;
  final String _host;
  bool _released = false;

  /// Frees the slot. Calling it more than once has no effect.
  void release() {
    if (_released) return;
    _released = true;
    _limiter._release(_host);
  }
}

/// The settings of [fetchFromNetwork].
@internal
final class NetworkSettings {
  const NetworkSettings({
    required this.responseTimeout,
    required this.idleTimeout,
    required this.retry,
  });

  final Duration responseTimeout;
  final Duration idleTimeout;
  final RetryOptions retry;
}

/// A response from the network with a body that reports timeouts and
/// cancellation as typed errors and frees its limiter slot when it ends.
@internal
final class NetworkResponse {
  NetworkResponse._({
    required this.response,
    required this.body,
    required this.requestTime,
    required this.responseTime,
    required this.attempts,
    required this._cancel,
  });

  /// The response of the inner client. Do not read its stream; read [body].
  final http.StreamedResponse response;

  /// The body. Must be listened to once, or cancelled with [cancel].
  final Stream<List<int>> body;

  /// When the request was sent.
  final DateTime requestTime;

  /// When the response headers arrived.
  final DateTime responseTime;

  /// How many times the request was sent.
  final int attempts;

  final void Function() _cancel;

  /// Aborts the request and discards the body.
  void cancel() => _cancel();

  /// The status code.
  int get statusCode => response.statusCode;

  /// The response headers (lower-case names).
  Map<String, String> get headers => response.headers;

  /// This response with [response] and [body] in place of its own, with
  /// the same times. Its [NetworkResponse.cancel] is the one of this
  /// response, unless [cancel] is given. A [body] that holds more than the
  /// body of this response (a read of the store, which the store keeps a
  /// file for until it ends) needs one: the given [cancel] is called in
  /// place of the one of this response, so it has to call that one itself,
  /// besides ending what else the body holds.
  NetworkResponse replace({
    required http.StreamedResponse response,
    required Stream<List<int>> body,
    void Function()? cancel,
  }) => NetworkResponse._(
    response: response,
    body: body,
    requestTime: requestTime,
    responseTime: responseTime,
    attempts: attempts,
    cancel: cancel ?? _cancel,
  );
}

enum _AbortReason { cancel, timeout }

final class _AttemptControl {
  final _trigger = Completer<void>();
  _AbortReason? reason;

  Future<void> get trigger => _trigger.future;

  bool get isAborted => _trigger.isCompleted;

  void abort(_AbortReason why) {
    if (_trigger.isCompleted) return;
    reason = why;
    _trigger.complete();
  }

  /// A trigger for one connection, completed with [trigger] or earlier.
  Completer<void> connection() {
    final connection = Completer<void>();
    trigger.whenComplete(() {
      if (!connection.isCompleted) connection.complete();
    }).ignore();
    return connection;
  }
}

/// How long a body may stay paused (its reader stopped reading) before its
/// download gives up its place in the limits and, when the body can be
/// continued with a Range request, its connection.
@internal
const pausedDownloadRelease = Duration(seconds: 2);

/// Whether the code runs on the web.
@internal
const bool isWebPlatform = bool.fromEnvironment('dart.library.js_interop');

/// The validator to send in `If-Range` for a response with [headers]: an
/// ETag that is not weak, or a `Last-Modified` at least one second before
/// the `Date` (RFC 9110 13.1.5), or null.
@internal
String? strongValidator(Map<String, String> headers) {
  final etag = headers['etag'];
  if (etag != null) return etag.trimLeft().startsWith('W/') ? null : etag;
  final lastModified = headers['last-modified'];
  final modified = parseHttpDate(lastModified);
  final date = parseHttpDate(headers['date']);
  if (modified == null || date == null) return null;
  return date.difference(modified) >= const Duration(seconds: 1)
      ? lastModified
      : null;
}

/// Sends a request built by [build] through [client], applying the concurrency
/// limit, the timeouts and the retries of [settings].
///
/// [build] receives the abort trigger to put on the request; it is called once
/// per attempt when [replayable] is true, and once more when the rest of a body
/// is requested, which was not read for a while. [beforeSending] is called
/// right before each of these, and can end the request, or the body, with an
/// exception. A failure (the exception or the status code) for which [isFinal]
/// returns true is not retried. Throws [NetCacheCancelledException],
/// [NetCacheTimeoutException] or [NetCacheNetworkException].
@internal
Future<NetworkResponse> fetchFromNetwork({
  required http.Client client,
  required http.BaseRequest Function(Future<void> abortTrigger) build,
  void Function()? beforeSending,
  required Uri url,
  required bool replayable,
  required NetworkSettings settings,
  required ConcurrencyLimiter limiter,
  required DateTime Function() clock,
  required Random random,
  Future<void>? abort,
  int? maxRetries,
  bool Function(Object failure)? isFinal,
  bool lowPriority = false,
  Future<void>? promote,
}) async {
  var low = lowPriority;
  promote?.whenComplete(() => low = false).ignore();
  final retries = replayable ? (maxRetries ?? settings.retry.maxRetries) : 0;
  var aborted = false;
  abort?.whenComplete(() => aborted = true).ignore();

  // The only place of the package that sends a request: every attempt, and
  // the rest of a paused body, right after [beforeSending] let it go. Not
  // async, so that nothing runs in between.
  (http.BaseRequest, Future<http.StreamedResponse>) send(
    Future<void> trigger, [
    Map<String, String> range = const {},
  ]) {
    beforeSending?.call();
    final request = build(trigger);
    request.headers.addAll(range);
    return (request, client.send(request));
  }

  for (var attempt = 0; ; attempt++) {
    if (aborted) throw NetCacheCancelledException(url);
    final slot = await limiter.acquire(
      url.host,
      abort,
      low: low,
      promote: promote,
    );
    if (aborted) {
      slot.release();
      throw NetCacheCancelledException(url);
    }
    final control = _AttemptControl();
    abort?.whenComplete(() => control.abort(_AbortReason.cancel)).ignore();
    final requestTime = clock();
    final http.StreamedResponse response;
    final timer = Timer(
      settings.responseTimeout,
      () => control.abort(_AbortReason.timeout),
    );
    // Aborts this connection: with the attempt, or when a paused body
    // gives up its connection.
    final connection = control.connection();
    final http.BaseRequest request;
    try {
      final (sent, answer) = send(connection.future);
      request = sent;
      response = await _race(answer, control);
    } catch (error, stack) {
      timer.cancel();
      slot.release();
      final converted = switch (control.reason) {
        _AbortReason.timeout => NetCacheTimeoutException(
          TimeoutPhase.response,
          settings.responseTimeout,
          url,
        ),
        _AbortReason.cancel => NetCacheCancelledException(url),
        null => convertNetworkError(error, url),
      };
      if (converted is Error) Error.throwWithStackTrace(converted, stack);
      if (converted is! NetCacheCancelledException &&
          attempt < retries &&
          !(isFinal?.call(converted) ?? false)) {
        await _wait(_backoff(settings.retry, attempt, random), abort, url);
        continue;
      }
      Error.throwWithStackTrace(converted, stack);
    }
    timer.cancel();
    final responseTime = clock();

    if (attempt < retries &&
        retryableStatuses.contains(response.statusCode) &&
        !(isFinal?.call(response.statusCode) ?? false)) {
      final delay =
          _retryAfter(response, responseTime) ??
          _backoff(settings.retry, attempt, random);
      if (delay <= settings.retry.maxDelay) {
        control.abort(_AbortReason.cancel);
        unawaited(_discard(response.stream));
        slot.release();
        await _wait(delay, abort, url);
        continue;
      }
    }

    // A body that can be continued with a Range request if its download
    // stops while paused. Not on the web: the `If-Range` header of the
    // continuation makes a cross-origin request need a CORS preflight that
    // the server may refuse, and most web servers use HTTP/2, where giving
    // up the slot is enough for other requests to the host to go on.
    final validator = strongValidator(response.headers);
    final continuable =
        !isWebPlatform &&
        replayable &&
        request.method == 'GET' &&
        response.statusCode == 200 &&
        validator != null &&
        !response.headers.containsKey('content-encoding') &&
        (response.headers['accept-ranges'] ?? '').toLowerCase().contains(
          'bytes',
        );
    final (body, cancelBody) = _wrapBody(
      response.stream,
      control: control,
      slot: slot,
      connection: connection,
      acquire: () => limiter.acquire(url.host, control.trigger),
      reconnect: continuable
          ? (offset, trigger) async {
              final (_, answer) = send(trigger, {
                'range': 'bytes=$offset-',
                'if-range': validator,
              });
              final reply = await _race(answer, control);
              return continuationOf(
                reply,
                offset: offset,
                validator: validator,
                first: response.headers,
                length: response.contentLength,
                url: url,
              );
            }
          : null,
      length: response.contentLength,
      responseTimeout: settings.responseTimeout,
      idleTimeout: settings.idleTimeout,
      url: url,
    );
    return NetworkResponse._(
      response: response,
      body: body,
      requestTime: requestTime,
      responseTime: responseTime,
      attempts: attempt + 1,
      cancel: cancelBody,
    );
  }
}

/// The rest of a body from [offset], from [reply] to a request with
/// `Range: bytes=<offset>-` and `If-Range: <validator>`, for a body whose
/// first response had the headers [first] and [length] bytes (null when
/// unknown).
///
/// Returns the body of [reply] and how many of its first bytes to skip.
/// A 206 must start at [offset] and end at the end of the body (0 bytes to
/// skip); a 200 must be the whole body again (its first [offset] bytes are
/// skipped). Both must have the validators of [first] and no
/// `Content-Encoding`. Otherwise throws [NetCacheNetworkException].
@internal
(Stream<List<int>>, int) continuationOf(
  http.StreamedResponse reply, {
  required int offset,
  required String validator,
  required Map<String, String> first,
  required int? length,
  required Uri url,
}) {
  final headers = reply.headers;
  final etag = headers['etag'];
  final lastModified = headers['last-modified'];
  // The validator is the ETag of the first response when it had one, or
  // its Last-Modified. A 206 says that the validator matched (If-Range):
  // a validator it leaves out is not compared. A 200 is sent when it did
  // not match, or when the server ignores Range: it must have the same
  // validator.
  final sameValidators = switch (reply.statusCode) {
    206 =>
      etag != null
          ? first.containsKey('etag') && etag == validator
          : lastModified == null || lastModified == first['last-modified'],
    _ =>
      first.containsKey('etag')
          ? etag == validator
          : etag == null && lastModified == validator,
  };
  int? skip;
  if (sameValidators && !headers.containsKey('content-encoding')) {
    switch (reply.statusCode) {
      case 206:
        final range = parseContentRange(headers['content-range']);
        // The complete length: the one of the 206, or of the first
        // response. Unknown for both, the end of the body is not known.
        final total = range?.length ?? length;
        if (range != null &&
            range.first == offset &&
            total != null &&
            range.last == total - 1 &&
            (length == null || total == length)) {
          skip = 0;
        }
      case 200:
        final size = reply.contentLength;
        if (length == null || size == null || size == length) skip = offset;
    }
  }
  if (skip == null) {
    unawaited(_discard(reply.stream));
    throw NetCacheNetworkException(
      'The server did not continue the paused download '
      '(status ${reply.statusCode})',
      url,
    );
  }
  return (reply.stream, skip);
}

/// Converts an error of an HTTP client into a [NetCacheException]. Errors
/// (programming mistakes) are returned unchanged.
@internal
Object convertNetworkError(Object error, Uri url) {
  return switch (error) {
    NetCacheException() => error,
    http.RequestAbortedException() => NetCacheCancelledException(url),
    TimeoutException(:final duration) => NetCacheTimeoutException(
      TimeoutPhase.response,
      duration ?? Duration.zero,
      url,
    ),
    http.ClientException(:final message) => NetCacheNetworkException(
      message,
      url,
      error,
    ),
    Exception() => NetCacheNetworkException(error.toString(), url, error),
    _ => error,
  };
}

/// Waits for [future], unless [control] is aborted first. A response that
/// arrives after the abort is discarded.
Future<http.StreamedResponse> _race(
  Future<http.StreamedResponse> future,
  _AttemptControl control,
) {
  final completer = Completer<http.StreamedResponse>();
  future.then(
    (response) {
      if (completer.isCompleted) {
        unawaited(_discard(response.stream));
      } else {
        completer.complete(response);
      }
    },
    onError: (Object error, StackTrace stack) {
      if (!completer.isCompleted) completer.completeError(error, stack);
    },
  );
  control.trigger.whenComplete(() {
    if (!completer.isCompleted) {
      completer.completeError(NetCacheCancelledException());
    }
  });
  return completer.future;
}

Future<void> _discard(Stream<List<int>> stream) async {
  try {
    await stream.listen(null, cancelOnError: true).cancel();
  } on Object {
    // The stream is being discarded.
  }
}

Duration _backoff(RetryOptions options, int attempt, Random random) {
  final base = options.baseDelay.inMicroseconds * pow(2, attempt);
  final jittered = base * (0.5 + random.nextDouble());
  final capped = min(jittered, options.maxDelay.inMicroseconds.toDouble());
  return Duration(microseconds: capped.round());
}

Duration? _retryAfter(http.StreamedResponse response, DateTime now) {
  if (response.statusCode != 429 && response.statusCode != 503) return null;
  final value = response.headers['retry-after'];
  if (value == null) return null;
  final seconds = parseDeltaSeconds(value);
  if (seconds != null) return Duration(seconds: seconds);
  final date = parseHttpDate(value);
  if (date == null) return null;
  final reference = parseHttpDate(response.headers['date']) ?? now;
  final wait = date.difference(reference);
  return wait.isNegative ? Duration.zero : wait;
}

Future<void> _wait(Duration delay, Future<void>? abort, Uri url) {
  final completer = Completer<void>();
  final timer = Timer(delay, () {
    if (!completer.isCompleted) completer.complete();
  });
  abort?.whenComplete(() {
    timer.cancel();
    if (!completer.isCompleted) {
      completer.completeError(NetCacheCancelledException(url));
    }
  });
  return completer.future;
}

/// Returns the body stream and a function that aborts it, whether or not
/// it was listened to.
///
/// A body paused for [pausedDownloadRelease] gives up its [slot], and with
/// [reconnect] also its connection: when it is read again, it takes a slot
/// again and continues from where it stopped with [reconnect], unless the
/// [length] of the body (when known) already arrived.
(Stream<List<int>>, void Function()) _wrapBody(
  Stream<List<int>> source, {
  required _AttemptControl control,
  required LimiterSlot slot,
  required Completer<void> connection,
  required Future<LimiterSlot> Function() acquire,
  required Future<(Stream<List<int>>, int)> Function(
    int offset,
    Future<void> trigger,
  )?
  reconnect,
  required int? length,
  required Duration responseTimeout,
  required Duration idleTimeout,
  required Uri url,
}) {
  late final StreamController<List<int>> controller;
  // Cancelled in fail(), onCancel and when the connection is given up.
  // ignore: cancel_subscriptions
  StreamSubscription<List<int>>? subscription;
  LimiterSlot? held = slot;
  var current = connection;
  Timer? idle;
  Timer? release;
  var finished = false;
  var listened = false;
  // Whether the connection was given up, to be continued with reconnect.
  var disconnected = false;
  var continuing = false;
  var delivered = 0;

  void finish() {
    if (finished) return;
    finished = true;
    idle?.cancel();
    release?.cancel();
    held?.release();
    held = null;
  }

  void fail(Object error, [StackTrace? stack]) {
    if (finished) return;
    finish();
    final sub = subscription;
    subscription = null;
    sub?.cancel().ignore();
    controller.addError(error, stack);
    unawaited(controller.close());
  }

  // Whether a reconnect waits for its response.
  var reconnecting = false;

  Object abortError() => control.reason != _AbortReason.timeout
      ? NetCacheCancelledException(url)
      : reconnecting
      ? NetCacheTimeoutException(TimeoutPhase.response, responseTimeout, url)
      : NetCacheTimeoutException(TimeoutPhase.idle, idleTimeout, url);

  // The source is paused once at most, so that one resume goes on.
  void pauseSource() {
    final sub = subscription;
    if (sub != null && !sub.isPaused) sub.pause();
  }

  void restartIdle() {
    idle?.cancel();
    idle = Timer(idleTimeout, () => control.abort(_AbortReason.timeout));
  }

  // [skip] bytes at the start of [stream] were already delivered: they
  // count as activity for the idle timeout, and are dropped.
  void listenTo(Stream<List<int>> stream, {int skip = 0}) {
    subscription = stream.listen(
      (data) {
        if (finished) return;
        var chunk = data;
        if (skip > 0) {
          restartIdle();
          if (chunk.length <= skip) {
            skip -= chunk.length;
            return;
          }
          chunk = chunk is Uint8List
              ? Uint8List.sublistView(chunk, skip)
              : chunk.sublist(skip);
          skip = 0;
        }
        delivered += chunk.length;
        restartIdle();
        controller.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        if (control.isAborted) {
          fail(abortError(), stack);
        } else {
          final converted = convertNetworkError(error, url);
          fail(converted, stack);
        }
      },
      onDone: () {
        if (finished) return;
        if (skip > 0) {
          subscription = null;
          fail(
            NetCacheNetworkException(
              'The server ended the body before the part already received',
              url,
            ),
          );
          return;
        }
        finish();
        subscription = null;
        unawaited(controller.close());
      },
      cancelOnError: true,
    );
  }

  // Paused long enough: other requests may have the slot and, when the
  // body can be continued, the connection.
  void giveUp() {
    if (finished || !controller.isPaused) return;
    held?.release();
    held = null;
    if (reconnect == null || disconnected) return;
    disconnected = true;
    final sub = subscription;
    subscription = null;
    sub?.cancel().ignore();
    if (!current.isCompleted) current.complete();
  }

  void pauseFor() {
    idle?.cancel();
    release?.cancel();
    release = Timer(pausedDownloadRelease, giveUp);
  }

  Future<void> continueBody() async {
    if (continuing) return;
    if (disconnected && length != null && delivered >= length) {
      // Every byte arrived before the connection was given up: only the
      // end of the body was missing.
      finish();
      unawaited(controller.close());
      return;
    }
    continuing = true;
    try {
      final taken = await acquire();
      if (finished) {
        taken.release();
        return;
      }
      if (controller.isPaused) {
        // Paused again meanwhile.
        taken.release();
        pauseFor();
        return;
      }
      held = taken;
      if (!disconnected) {
        restartIdle();
        subscription?.resume();
        return;
      }
      final next = control.connection();
      current = next;
      final timer = Timer(
        responseTimeout,
        () => control.abort(_AbortReason.timeout),
      );
      final (Stream<List<int>>, int) rest;
      reconnecting = true;
      try {
        rest = await reconnect!(delivered, next.future);
      } finally {
        timer.cancel();
      }
      // Left true on an error, which it describes.
      reconnecting = false;
      if (finished) {
        unawaited(_discard(rest.$1));
        return;
      }
      disconnected = false;
      listenTo(rest.$1, skip: rest.$2);
      if (controller.isPaused) {
        pauseSource();
        pauseFor();
      } else {
        restartIdle();
      }
    } catch (error, stack) {
      if (control.isAborted) {
        fail(abortError(), stack);
      } else {
        final converted = convertNetworkError(error, url);
        fail(converted, stack);
      }
    } finally {
      continuing = false;
    }
  }

  controller = StreamController<List<int>>(
    onListen: () {
      listened = true;
      if (control.isAborted) {
        fail(abortError());
        return;
      }
      control.trigger.whenComplete(() => fail(abortError()));
      restartIdle();
      listenTo(source);
    },
    onPause: () {
      pauseSource();
      pauseFor();
    },
    onResume: () {
      release?.cancel();
      if (finished) return;
      if (held != null && !disconnected) {
        restartIdle();
        subscription?.resume();
        return;
      }
      unawaited(continueBody());
    },
    onCancel: () {
      final sub = subscription;
      subscription = null;
      if (!finished) {
        finish();
        control.abort(_AbortReason.cancel);
      }
      // The cancel future of the source is not returned: it may belong to
      // the root zone, which would delay events in a fake-time zone.
      sub?.cancel().ignore();
    },
  );
  void cancel() {
    control.abort(_AbortReason.cancel);
    if (!listened) {
      // Listening and cancelling releases the slot and the inner stream.
      controller.stream.listen(null, onError: (Object _) {}).cancel().ignore();
    }
  }

  return (controller.stream, cancel);
}

/// Copies [request] for sending with [url], [headers] and [abortTrigger].
/// Returns null when the request type cannot be copied.
@internal
http.BaseRequest? copyRequest(
  http.BaseRequest request, {
  required Uri url,
  required Map<String, String> headers,
  required Future<void> abortTrigger,
}) {
  final http.BaseRequest copy;
  switch (request) {
    case http.Request():
      final r = http.AbortableRequest(
        request.method,
        url,
        abortTrigger: abortTrigger,
      );
      r.headers.addAll(headers);
      if (request.bodyBytes.isNotEmpty) r.bodyBytes = request.bodyBytes;
      copy = r;
    default:
      return null;
  }
  copy
    ..followRedirects = request.followRedirects
    ..maxRedirects = request.maxRedirects
    ..persistentConnection = request.persistentConnection;
  return copy;
}
