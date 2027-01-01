import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import '../byte_range.dart';
import '../cache_info.dart';
import '../errors.dart';
import '../net_cache.dart';
import '../responses.dart';

/// A local HTTP server that lets video and audio players, which do their
/// own networking, load media through a [NetCache].
///
/// Give the player the URL from [urlFor] instead of the media's own URL.
/// The proxy fetches the original URL through [cache] and streams the
/// response to the player while it is stored, so playback starts before
/// the download ends, and media that was played to the end plays again
/// without the network.
///
/// ```dart
/// final proxy = await NetCacheProxy.start(cache: cache);
/// final playUrl = proxy.urlFor(Uri.parse('https://example.com/movie.mp4'));
/// // Give playUrl to the player.
/// await proxy.close();
/// ```
///
/// Security: the proxy listens on 127.0.0.1 only, on a port the system
/// chooses. Its URLs contain a random token (32 bytes from
/// `Random.secure()`), and a request without it is refused with 403, since
/// other apps on the device can connect to the port too. The proxy takes a
/// new token at each sign-out (see below). It fetches only from origins
/// registered with [urlFor] (or found in an HLS playlist), so it cannot be
/// used to reach other hosts. Headers given to [urlFor] (such as an access
/// token) stay in the proxy and are not part of the URL.
///
/// Signing out: when the user signs out (`clearAuthorized` or `clear` of
/// [cache]; of a shared cache, `clear` alone: `clearAuthorized` leaves
/// them there), the URLs that [urlFor] made before stop working, also
/// those made without headers: the proxy takes a new token in the call.
/// From the call on, it answers the requests that come for them with 403
/// and sends nothing for them. It closes the connections of the requests
/// for URLs made with headers that it had accepted before the call, once
/// the call has removed the responses from the store; a download that
/// another request of the app shares goes on for that request. After the
/// call, nothing more is sent to the server for them, such as one that
/// waited to be sent, a retry or a revalidation (but in a shared cache,
/// whose requests that are not authorized ones go on until they are ended);
/// see `NetCache.clearAuthorized` for what becomes of the responses of
/// requests in progress. Make the URLs anew, with the headers of the next
/// user (and those without headers too), and use them when the call has
/// returned. The proxy does not close the connections of the requests for
/// URLs made without headers that it had accepted before the call, but one
/// that still waits then gets a 502, and a body that the player stopped
/// reading for 2 seconds or more can end when it is read on ([onError] is
/// told of neither). The URLs of the proxy in a playlist that one of them
/// gets have the earlier token, and are refused.
///
/// A proxy URL has the form
/// `http://127.0.0.1:<port>/<token>/<origin>/<path>?<query>`, where
/// `<origin>` numbers a scheme, host and port with their headers, and
/// `<path>` and `<query>` are the original ones. Relative URLs in
/// playlists and manifests therefore point to the proxy without changes.
///
/// Ranges: a request for the whole body (no `Range`, or `bytes=0-`) is a
/// normal cached fetch, streamed to the player while it is stored; when
/// the player disconnects, the fetch is cancelled, and the next request
/// starts from the beginning. Other ranges are answered from a complete
/// stored body, or else sent to the server as they are and not stored.
///
/// HLS: a playlist (by its `Content-Type`, or a body that starts with
/// `#EXTM3U`) is returned with its URLs (segments, other playlists, and
/// `URI` attributes such as those of `EXT-X-MAP` and `EXT-X-MEDIA`)
/// pointing to the proxy. The URLs of keys (`EXT-X-KEY`,
/// `EXT-X-SESSION-KEY`) are made absolute and point to the server, so
/// that keys never pass through the proxy or reach the disk. The cache
/// stores the original playlist, which is rewritten each time it is
/// returned. Other manifests (such as DASH) are not rewritten: their
/// relative URLs go through the proxy, their absolute URLs go to the
/// server directly and are not cached.
///
/// On iOS, a listening socket can stop working while the app is in the
/// background: call [ensureRunning] when the app resumes.
final class NetCacheProxy {
  NetCacheProxy._({
    required this.cache,
    required this.headersForOtherHosts,
    required this.maxPlaylistBytes,
    required this.onRestart,
    required this.onError,
  }) : _token = _newToken(),
       _tokenSignOuts = cache.signOutCount;

  /// Starts a proxy for [cache].
  ///
  /// - [headersForOtherHosts]: whether URLs that an HLS playlist points to
  ///   on another origin (scheme, host and port) are fetched with the
  ///   headers of the playlist (false: only URLs of the playlist's origin
  ///   are).
  /// - [maxPlaylistBytes]: the largest HLS playlist that is rewritten (4
  ///   MB); a larger one is returned as it is.
  /// - [onRestart]: called with the new [port] when [ensureRunning] had to
  ///   listen on another port. URLs from [urlFor] change with the port.
  ///   They also change at a sign-out (see "Signing out" above), which
  ///   does not call it.
  /// - [onError]: called for errors that are not returned to the player as
  ///   a response.
  static Future<NetCacheProxy> start({
    required NetCache cache,
    bool headersForOtherHosts = false,
    int maxPlaylistBytes = 4 * 1024 * 1024,
    void Function(int port)? onRestart,
    void Function(Object error, StackTrace stackTrace)? onError,
  }) async {
    final proxy = NetCacheProxy._(
      cache: cache,
      headersForOtherHosts: headersForOtherHosts,
      maxPlaylistBytes: maxPlaylistBytes,
      onRestart: onRestart,
      onError: onError,
    );
    await proxy._listen(0);
    // Once it listens: a start that fails leaves nothing that listens to
    // the cache. No URL is made before start returns, so no change
    // meanwhile has anything to forget.
    proxy._changes = cache.updates.listen(proxy._forgetSignedOut);
    return proxy;
  }

  /// The cache that responses go through.
  final NetCache cache;

  /// Whether URLs that an HLS playlist points to on another host are
  /// fetched with the headers of the playlist.
  final bool headersForOtherHosts;

  /// The largest HLS playlist that is rewritten.
  final int maxPlaylistBytes;

  /// Called with the new port when [ensureRunning] listens on another one.
  final void Function(int port)? onRestart;

  /// Called for errors that are not returned to the player as a response.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// The token of the URLs: a new one after each sign-out (see
  /// [_currentToken]).
  String _token;

  /// `NetCache.signOutCount` of [cache] when [_token] was taken.
  int _tokenSignOuts;

  /// The token of the URLs made now, and the one that requests must have.
  ///
  /// Taken anew when the user signed out since [_token] was taken: from
  /// the call of the sign-out on (the number changes in the call itself),
  /// the URLs made before are refused, also those made without headers,
  /// and a URL made during the call or after it has the new token.
  String get _currentToken {
    final signOuts = cache.signOutCount;
    if (signOuts != _tokenSignOuts) {
      _token = _newToken();
      _tokenSignOuts = signOuts;
      // And the lengths of the bodies of earlier responses: the body of
      // the next user at the same URL may have another one (see _serve).
      _lengths.clear();
    }
    return _token;
  }

  HttpServer? _server;
  bool _listening = false;
  bool _closed = false;
  int _port = 0;
  Future<void>? _restarting;

  /// Origin ids by scheme, host, port and headers.
  final _originIds = <String, int>{};

  /// The origins by id, the least recently used first.
  final _origins = <int, _Origin>{};
  var _nextOrigin = 0;

  /// The most origins kept: the least recently used goes beyond it, and
  /// the URLs made for it are refused.
  static const _maxOrigins = 1024;

  /// The number of origins kept.
  @visibleForTesting
  int get originCount => _origins.length;

  /// The requests in progress.
  final _exchanges = <_Exchange>{};

  /// The changes of [cache], for the sign-outs (see [_forgetSignedOut]).
  StreamSubscription<CacheChange>? _changes;

  /// Whether the user signed out since [origin] was given its headers: the
  /// headers are then those of a user who is gone, and are sent no more.
  ///
  /// Asked of the cache each time, and not learnt from its `cleared`
  /// change: that change comes when the sign-out has removed what was
  /// stored, and a request sent with those headers while the sign-out is
  /// at work would be one of the next user for the cache (stored). The
  /// number changes in the call of the sign-out itself, and a request takes
  /// its own in `NetCache.send` before it waits for anything: so a request
  /// that the proxy passed to the cache before the sign-out is one from
  /// before it for the cache (which stores nothing of an authorized one), and
  /// none is passed to the cache after it.
  bool _signedOut(_Origin origin) =>
      origin.signOuts != null && origin.signOuts != cache.signOutCount;

  /// At the `cleared` change of [cache] (`clearAuthorized`, `clear`):
  /// forgets the origins with headers of a user who signed out, so that
  /// they no longer count, and ends their requests in progress.
  void _forgetSignedOut(CacheChange change) {
    // A shortcut, and no guard: only a sign-out makes an origin one of a
    // user who signed out, and a sign-out that removed what was stored
    // ends with this change. Without this line the origins would be
    // looked at at every change, with the same result, except after a
    // sign-out that did not come to this change (a `clear` of a shared
    // cache that its store failed): there the next change of any kind
    // would do what this one does.
    if (change.type != CacheChangeType.cleared) return;
    _origins.removeWhere((_, origin) {
      if (!_signedOut(origin)) return false;
      _originIds.remove(origin.signature);
      return true;
    });
    assert(_originIds.length == _origins.length, 'an id names no origin');
    for (final exchange in _exchanges.toList()) {
      if (_signedOut(exchange.origin)) exchange.destroy();
    }
  }

  /// The lengths of bodies, by original URL, from earlier responses.
  final _lengths = <String, int>{};

  void _rememberLength(Uri url, int length) {
    final key = url.toString();
    _lengths.remove(key);
    _lengths[key] = length;
    if (_lengths.length > 1000) _lengths.remove(_lengths.keys.first);
  }

  /// The port the proxy listens on.
  int get port => _port;

  /// Whether [close] was called.
  bool get isClosed => _closed;

  static String _newToken() {
    final random = Random.secure();
    final bytes = Uint8List.fromList([
      for (var i = 0; i < 32; i++) random.nextInt(256),
    ]);
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  void _checkOpen() {
    if (_closed) throw StateError('The NetCacheProxy is closed.');
  }

  /// The proxy URL for [url] (http or https), to give to a player.
  /// [headers] are sent with each request for it, and for the relative
  /// URLs of its playlists or manifests.
  ///
  /// The URL stops working at the next sign-out of [cache], which gives
  /// the proxy a new token (see "Signing out" in [NetCacheProxy]), when
  /// the proxy listens on another [port], when more than 1,024 other
  /// origins were used since (see HLS in the README), and when the proxy
  /// is closed.
  Uri urlFor(Uri url, {Map<String, String>? headers}) {
    _checkOpen();
    if (!(url.isScheme('http') || url.isScheme('https')) || url.host.isEmpty) {
      throw ArgumentError.value(url, 'url', 'must be an http or https URL');
    }
    if (url.userInfo.isNotEmpty) {
      throw ArgumentError.value(
        url,
        'url',
        'must not contain credentials; pass them in headers',
      );
    }
    return _proxyUrl(_register(url, headers ?? const {}), url, _currentToken);
  }

  /// The id of the origin of [url] with [headers]. [signOuts] is given for
  /// the URLs of a playlist: the number of the origin that the playlist
  /// came from, whose headers these are (a playlist that was requested
  /// before a sign-out and arrives after it makes no usable URL).
  int _register(Uri url, Map<String, String> headers, {int? signOuts}) {
    final normalized = {
      for (final MapEntry(:key, :value) in headers.entries)
        key.toLowerCase(): value,
    };
    final names = normalized.keys.toList()..sort();
    final base = Uri(
      scheme: url.scheme.toLowerCase(),
      host: url.host.toLowerCase(),
      port: url.port,
    ).toString();
    // Without headers, nothing of a user is sent: no number.
    final since = normalized.isEmpty ? null : signOuts ?? cache.signOutCount;
    // The number is part of the signature: headers given again after a
    // sign-out make a new origin, and the URLs made before stay refused.
    final signature = jsonEncode([
      base,
      since,
      for (final name in names) [name, normalized[name]],
    ]);
    final known = _originIds[signature];
    if (known != null) {
      _origins[known] = _origins.remove(known)!;
      return known;
    }
    final id = _nextOrigin++;
    _originIds[signature] = id;
    _origins[id] = _Origin(
      base,
      url.host.toLowerCase(),
      Map.unmodifiable(normalized),
      signature,
      since,
    );
    if (_origins.length > _maxOrigins) {
      final oldest = _origins.keys.first;
      _originIds.remove(_origins.remove(oldest)!.signature);
    }
    return id;
  }

  /// The URL of the proxy, with [token], for [url] of [origin].
  Uri _proxyUrl(int origin, Uri url, String token) {
    final path = url.path.isEmpty ? '/' : url.path;
    final query = url.hasQuery ? '?${url.query}' : '';
    return Uri.parse('http://127.0.0.1:$_port/$token/$origin$path$query');
  }

  Future<void> _listen(int port) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    if (_closed) {
      // Closed while binding.
      await server.close(force: true);
      return;
    }
    _server = server;
    _port = server.port;
    _listening = true;
    void stopped() {
      if (identical(_server, server)) _listening = false;
    }

    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error, StackTrace stack) {
        stopped();
        _report(error, stack);
      },
      onDone: stopped,
    );
  }

  /// Listens again when the proxy stopped listening (on iOS, after the app
  /// was in the background), on the same port when it is free. When the
  /// port changes, [onRestart] is called. The token (until the next
  /// sign-out) and the registered origins stay.
  Future<void> ensureRunning() {
    _checkOpen();
    return _restarting ??= _restart().whenComplete(() => _restarting = null);
  }

  Future<void> _restart() async {
    if (_listening && await _accepts()) return;
    final previous = _port;
    final old = _server;
    _server = null;
    _listening = false;
    try {
      await old?.close(force: true);
    } on Object {
      // Already broken.
    }
    if (_closed) return;
    try {
      await _listen(previous);
    } on SocketException {
      await _listen(0);
    }
    if (_port != previous) onRestart?.call(_port);
  }

  /// Whether a connection to the port is accepted.
  Future<bool> _accepts() async {
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _port,
        timeout: const Duration(seconds: 1),
      );
      socket.destroy();
      return true;
    } on Object {
      return false;
    }
  }

  /// Stops listening, for tests of [ensureRunning].
  @visibleForTesting
  Future<void> debugStopListening() async {
    final server = _server;
    _server = null;
    _listening = false;
    await server?.close(force: true);
  }

  /// Stops listening and cancels the requests in progress.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    unawaited(_changes?.cancel());
    for (final exchange in _exchanges.toList()) {
      exchange.destroy();
    }
    final server = _server;
    _server = null;
    _listening = false;
    await server?.close(force: true);
  }

  void _report(Object error, StackTrace stack) {
    final handler = onError;
    if (handler == null) return;
    try {
      handler(error, stack);
    } on Object {
      // A failing handler must not break the proxy.
    }
  }

  bool _isToken(String given) {
    final token = _currentToken;
    if (given.length != token.length) return false;
    var difference = 0;
    for (var i = 0; i < given.length; i++) {
      difference |= given.codeUnitAt(i) ^ token.codeUnitAt(i);
    }
    return difference == 0;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final target = _targetOf(request.uri);
    if (target == null) return _refuse(response, HttpStatus.forbidden);
    final method = request.method;
    if (method != 'GET' && method != 'HEAD') {
      response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
      return _refuse(response, HttpStatus.methodNotAllowed);
    }
    final range = request.headers.value(HttpHeaders.rangeHeader);
    // Closed by the exchange.
    // ignore: close_sinks
    final Socket socket;
    try {
      // The proxy writes the response itself, so that it sees when the
      // player disconnects and can cancel the fetch.
      socket = await response.detachSocket(writeHeaders: false);
    } on Object {
      return;
    }
    final exchange = _Exchange(socket, target.$1);
    _exchanges.add(exchange);
    var complete = false;
    try {
      await _serve(exchange, target, head: method == 'HEAD', range: range);
      complete = true;
    } on Object catch (error, stack) {
      exchange.cancel();
      if (!exchange.headersSent && !exchange.gone) {
        // Not a response of the server: the fetch failed.
        final status = error is NetCacheTimeoutException
            ? HttpStatus.gatewayTimeout
            : HttpStatus.badGateway;
        try {
          exchange.writeHead(status, _reasons[status]!, const {}, length: 0);
          complete = true;
        } on Object {
          // The connection was closed meanwhile.
        }
      }
      if (!_closed &&
          !exchange.gone &&
          error is! NetCacheCancelledException &&
          error is! SocketException &&
          error is! _PlayerGone) {
        _report(error, stack);
      }
    } finally {
      _exchanges.remove(exchange);
      // After an error in the body, the connection closes without the end
      // of the body, so the player sees that it was cut.
      await exchange.close(graceful: complete);
    }
  }

  static Future<void> _refuse(HttpResponse response, int status) async {
    try {
      response
        ..statusCode = status
        ..contentLength = 0;
      await response.close();
    } on Object {
      // The player disconnected.
    }
  }

  /// The origin, the original URL and the token of a proxy URL, or null
  /// when the token or the origin is wrong.
  (_Origin, Uri, String)? _targetOf(Uri uri) {
    final path = uri.path;
    if (!path.startsWith('/')) return null;
    final rest = path.substring(1);
    final slash = rest.indexOf('/');
    if (slash < 0) return null;
    final token = rest.substring(0, slash);
    if (!_isToken(token)) return null;
    final after = rest.substring(slash + 1);
    final next = after.indexOf('/');
    final id = int.tryParse(next < 0 ? after : after.substring(0, next));
    final origin = id == null ? null : _origins.remove(id);
    if (origin == null) return null;
    // The most recently used last.
    _origins[id!] = origin;
    final originalPath = next < 0 ? '/' : after.substring(next);
    final query = uri.hasQuery ? '?${uri.query}' : '';
    return (origin, Uri.parse('${origin.base}$originalPath$query'), token);
  }

  Future<void> _serve(
    _Exchange exchange,
    (_Origin, Uri, String) target, {
    required bool head,
    required String? range,
  }) async {
    final (origin, url, token) = target;
    final parsed = range == null ? null : ByteRange.parse(range);
    // A range from the start to the end of the body (players ask for one
    // after a probe such as `bytes=0-1` told them the length) is the whole
    // body too.
    final known = _lengths[url.toString()];
    final last = parsed?.last;
    final whole =
        range == null ||
        (parsed != null &&
            parsed.first == 0 &&
            (last == null || (known != null && last >= known - 1)));
    // Checked here, and nowhere else: this is the one place where the
    // proxy sends a request (the URLs of a playlist are only registered,
    // and are requested through here). No wait may come between this
    // check and the call of `cache.send` below: the user may sign out
    // during a wait (as while the proxy took the connection over, before
    // this), and the request would then be sent with the headers of that
    // user, as a request of the next one. (Without headers too: a sign-out
    // ends every URL.)
    if (_signedOut(origin) || !_isToken(token)) {
      exchange.writeHead(
        HttpStatus.forbidden,
        _reasons[HttpStatus.forbidden]!,
        const {},
        length: 0,
      );
      return;
    }
    final outgoing = http.Request(head ? 'HEAD' : 'GET', url)
      ..headers.addAll(origin.headers);
    if (!whole) outgoing.headers[HttpHeaders.rangeHeader] = range;
    final upstream = await cache.send(outgoing, abortTrigger: exchange.abort);
    final body = StreamIterator(upstream.stream);
    try {
      await _forward(
        exchange,
        upstream,
        body,
        url: url,
        origin: origin,
        token: token,
        head: head,
        wholeRange: whole && range != null,
      );
    } finally {
      await body.cancel();
    }
  }

  Future<void> _forward(
    _Exchange exchange,
    CachedStreamedResponse upstream,
    StreamIterator<List<int>> body, {
    required Uri url,
    required _Origin origin,
    required String token,
    required bool head,
    required bool wholeRange,
  }) async {
    final headers = upstream.headers;
    var status = upstream.statusCode;
    final encoded = headers.containsKey('content-encoding');
    int? length = encoded ? null : upstream.contentLength;
    final contentType = headers['content-type'];
    final playlistType = _isPlaylistType(contentType);
    final total = switch (status) {
      HttpStatus.ok => length,
      HttpStatus.partialContent => parseContentRange(
        headers['content-range'],
      )?.length,
      _ => null,
    };
    // Not that of a user who signed out meanwhile (see _currentToken).
    if (total != null && !encoded && !_signedOut(origin) && _isToken(token)) {
      _rememberLength(url, total);
    }

    // The first bytes, to recognize a playlist.
    final first = <List<int>>[];
    var firstBytes = 0;
    var ended = false;
    Uint8List? playlist;
    if (status == HttpStatus.ok && !head) {
      while (firstBytes < 16) {
        if (!await body.moveNext()) {
          ended = true;
          break;
        }
        first.add(body.current);
        firstBytes += body.current.length;
      }
      if (playlistType || _startsLikePlaylist(first)) {
        final builder = BytesBuilder(copy: false);
        first.forEach(builder.add);
        while (!ended && builder.length <= maxPlaylistBytes) {
          if (!await body.moveNext()) {
            ended = true;
            break;
          }
          builder.add(body.current);
        }
        if (ended) {
          playlist = _rewrite(builder.takeBytes(), upstream.url, origin, token);
        } else {
          // Too large: returned as it is.
          first
            ..clear()
            ..add(builder.takeBytes());
        }
      }
    }

    final connection = headers['connection'];
    final listed = {
      if (connection != null)
        for (final name in connection.split(',')) name.trim().toLowerCase(),
    };
    final out = <String, String>{
      for (final MapEntry(:key, :value) in headers.entries)
        if (!_dropped.contains(key) &&
            !listed.contains(key) &&
            !(playlist != null && (key == 'etag' || key == 'accept-ranges')))
          key: value,
    };
    var reason = upstream.reasonPhrase ?? _reasons[status] ?? '';
    if (playlist != null) {
      length = playlist.length;
    } else if (head && !_isMediaType(contentType)) {
      // It may be a playlist, which is rewritten to another length.
      length = null;
    } else if (wholeRange &&
        status == HttpStatus.ok &&
        length != null &&
        length > 0) {
      // The player asked for the whole body as a range.
      status = HttpStatus.partialContent;
      reason = _reasons[status]!;
      out['content-range'] = 'bytes 0-${length - 1}/$length';
      out['accept-ranges'] = 'bytes';
    }
    exchange.writeHead(status, reason, out, length: length, body: !head);
    if (head) {
      // Its body, which is empty, is asked for too, and is cancelled once
      // the answer is written: until then the request counts as one in
      // progress for the cache, and holds a connection. Not waited for: the
      // answer is complete without it.
      unawaited(body.moveNext().then((_) {}, onError: (Object _) {}));
      await exchange.finish();
      return;
    }
    if (playlist != null) {
      await exchange.add(playlist);
    } else {
      for (final chunk in first) {
        await exchange.add(chunk);
      }
      while (!ended && await body.moveNext()) {
        await exchange.add(body.current);
      }
    }
    await exchange.finish();
  }

  /// [bytes] of a playlist fetched from [url], with its URLs pointing to
  /// the proxy (and those of keys to the server).
  ///
  /// The URLs get [token], that of the request of the playlist, and not
  /// the current one: a playlist that was requested before a sign-out and
  /// arrives after it makes URLs that are refused, also those without
  /// headers (an earlier URL would otherwise give the token of the next
  /// user).
  Uint8List _rewrite(Uint8List bytes, Uri url, _Origin origin, String token) {
    final bom =
        bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF;
    final text = utf8.decode(
      bom ? Uint8List.sublistView(bytes, 3) : bytes,
      allowMalformed: true,
    );
    String proxied(String reference, {required bool key}) {
      final Uri resolved;
      try {
        resolved = url.resolve(reference.trim());
      } on FormatException {
        return reference;
      }
      if (!(resolved.isScheme('http') || resolved.isScheme('https')) ||
          resolved.host.isEmpty) {
        return reference;
      }
      if (key) return resolved.toString();
      // The same scheme, host and port.
      final sameOrigin =
          Uri(
            scheme: resolved.scheme.toLowerCase(),
            host: resolved.host.toLowerCase(),
            port: resolved.port,
          ).toString() ==
          origin.base;
      // Never from https to http, where they would travel in cleartext.
      final downgrade =
          origin.base.startsWith('https:') && resolved.isScheme('http');
      final headers = !downgrade && (sameOrigin || headersForOtherHosts)
          ? origin.headers
          : const <String, String>{};
      return _proxyUrl(
        _register(resolved, headers, signOuts: origin.signOuts),
        resolved,
        token,
      ).toString();
    }

    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      var end = '';
      if (line.endsWith('\r')) {
        end = '\r';
        line = line.substring(0, line.length - 1);
      }
      if (line.trim().isEmpty) continue;
      if (line.startsWith('#')) {
        if (!line.startsWith('#EXT')) continue;
        final colon = line.indexOf(':');
        final tag = colon < 0 ? line : line.substring(0, colon);
        final key = tag == '#EXT-X-KEY' || tag == '#EXT-X-SESSION-KEY';
        line = line.replaceAllMapped(
          _uriAttribute,
          (m) => 'URI="${proxied(m[1]!, key: key)}"',
        );
      } else {
        line = proxied(line, key: false);
      }
      lines[i] = '$line$end';
    }
    return utf8.encode('${bom ? '\uFEFF' : ''}${lines.join('\n')}');
  }
}

/// A `URI` attribute of an HLS tag.
final _uriAttribute = RegExp('(?<=[:,])URI="([^"]*)"');

/// Response headers that are not passed to the player: hop-by-hop
/// headers, those that the proxy sets, and cookies.
const _dropped = {
  'connection',
  'keep-alive',
  'te',
  'transfer-encoding',
  'upgrade',
  'proxy-authenticate',
  'proxy-authorization',
  'trailer',
  'content-length',
  'content-encoding',
  'set-cookie',
  'set-cookie2',
};

const _playlistTypes = {
  'application/vnd.apple.mpegurl',
  'application/x-mpegurl',
  'audio/mpegurl',
  'audio/x-mpegurl',
};

/// Whether [contentType] is a video, audio (but not playlist) or image
/// type.
bool _isMediaType(String? contentType) {
  if (contentType == null || _isPlaylistType(contentType)) return false;
  final type = contentType.trim().toLowerCase();
  return type.startsWith('video/') ||
      type.startsWith('audio/') ||
      type.startsWith('image/');
}

bool _isPlaylistType(String? contentType) {
  if (contentType == null) return false;
  final semicolon = contentType.indexOf(';');
  final type =
      (semicolon < 0 ? contentType : contentType.substring(0, semicolon))
          .trim()
          .toLowerCase();
  return _playlistTypes.contains(type);
}

/// Whether [chunks] start with `#EXTM3U`, after an optional UTF-8 byte
/// order mark.
bool _startsLikePlaylist(List<List<int>> chunks) {
  const marker = [0x23, 0x45, 0x58, 0x54, 0x4D, 0x33, 0x55]; // #EXTM3U
  const bom = [0xEF, 0xBB, 0xBF];
  final start = <int>[];
  for (final chunk in chunks) {
    for (final byte in chunk) {
      start.add(byte);
      if (start.length == bom.length + marker.length) break;
    }
    if (start.length == bom.length + marker.length) break;
  }
  bool at(int offset, List<int> expected) {
    if (start.length < offset + expected.length) return false;
    for (var i = 0; i < expected.length; i++) {
      if (start[offset + i] != expected[i]) return false;
    }
    return true;
  }

  return at(0, marker) || (at(0, bom) && at(bom.length, marker));
}

/// A scheme, host and port with the headers sent to it.
final class _Origin {
  _Origin(this.base, this.host, this.headers, this.signature, this.signOuts);

  /// The scheme, host and port, as a URL without a path.
  final String base;

  /// The host, in lower case.
  final String host;

  final Map<String, String> headers;

  /// The key of this origin in the ids by signature.
  final String signature;

  /// `NetCache.signOutCount` when [headers] were given, or null without
  /// headers.
  final int? signOuts;
}

const _reasons = {
  200: 'OK',
  206: 'Partial Content',
  304: 'Not Modified',
  403: 'Forbidden',
  404: 'Not Found',
  416: 'Range Not Satisfiable',
  502: 'Bad Gateway',
  504: 'Gateway Timeout',
};

final _crlf = Uint8List.fromList([13, 10]);

/// The player disconnected.
final class _PlayerGone implements Exception {
  const _PlayerGone();
}

/// A request in progress, on the connection taken over from the server.
final class _Exchange {
  _Exchange(this.socket, this.origin) {
    socket.listen(
      (_) {},
      onDone: _leave,
      onError: (Object _) => _leave(),
      cancelOnError: true,
    );
  }

  final Socket socket;

  /// The origin that the request is for.
  final _Origin origin;
  final _abort = Completer<void>();
  final _gone = Completer<void>();
  bool headersSent = false;
  bool _chunked = false;

  /// Completes when the fetch is to be cancelled.
  Future<void> get abort => _abort.future;

  /// Whether the player disconnected.
  bool get gone => _gone.isCompleted;

  void _leave() {
    if (!_gone.isCompleted) _gone.complete();
    cancel();
  }

  void cancel() {
    if (!_abort.isCompleted) _abort.complete();
  }

  /// Cancels the fetch and closes the connection at once.
  void destroy() {
    _leave();
    socket.destroy();
  }

  /// Writes the status line and [headers], with [length] or else (when
  /// there is a [body]) chunked transfer coding.
  void writeHead(
    int status,
    String reason,
    Map<String, String> headers, {
    int? length,
    bool body = true,
  }) {
    // Line breaks in a reason phrase would start headers of their own.
    final out = StringBuffer(
      'HTTP/1.1 $status ${reason.replaceAll(_lineBreaks, ' ')}\r\n',
    );
    for (final MapEntry(:key, :value) in headers.entries) {
      out.write('$key: ${value.replaceAll(_lineBreaks, ' ')}\r\n');
    }
    if (length != null) {
      out.write('content-length: $length\r\n');
    } else if (body) {
      _chunked = true;
      out.write('transfer-encoding: chunked\r\n');
    }
    out.write('connection: close\r\n\r\n');
    socket.add(utf8.encode(out.toString()));
    headersSent = true;
  }

  /// Writes [bytes] of the body, and waits until the socket took them.
  Future<void> add(List<int> bytes) async {
    if (bytes.isEmpty) return;
    if (_chunked) {
      socket
        ..add(ascii.encode(bytes.length.toRadixString(16)))
        ..add(_crlf)
        ..add(bytes)
        ..add(_crlf);
    } else {
      socket.add(bytes);
    }
    await _flush();
  }

  /// Ends the body.
  Future<void> finish() async {
    if (_chunked) socket.add(ascii.encode('0\r\n\r\n'));
    await _flush();
  }

  Future<void> _flush() async {
    if (gone) throw const _PlayerGone();
    // A flush can wait forever once the player is gone.
    await Future.any([socket.flush(), _gone.future]);
    if (gone) throw const _PlayerGone();
  }

  /// Closes the connection: after the data written, when [graceful], or at
  /// once.
  Future<void> close({required bool graceful}) async {
    if (graceful && !gone) {
      try {
        await Future.any([socket.close(), _gone.future])
            .timeout(const Duration(seconds: 10));
      } on Object {
        // The player disconnected.
      }
    }
    socket.destroy();
  }
}

final _lineBreaks = RegExp('[\r\n]');
