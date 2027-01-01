import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:net_cache/testing.dart';

/// The cookies of an HTTP client: the number of a session, if any.
class Cookies {
  int? session;

  /// Whether the client also has a token that renews the session.
  var renews = false;
}

/// A server that knows its users by a cookie, and what it was sent.
class SessionServer {
  /// The user of each session that has not ended.
  final sessions = <int, String>{};

  /// The requests, but those about a session: the user, the method and the
  /// path.
  final sent = <String>[];

  /// Completed when the server answers the requests to `/slow`.
  var answer = Completer<void>();

  /// How the server answers the next request that ends a session or signs a
  /// user in (`DELETE` or `POST`): it fails before it did it, or after, or its
  /// answer comes too late (at [comesLate]).
  String? fails;

  /// Gives the client the cookies of the answer that comes too late.
  void Function() comesLate = () {};

  /// Whether the server does not answer at all.
  var isDown = false;

  /// Called when a request about a session is there, before it is answered.
  FutureOr<void> Function(http.BaseRequest request)? onSession;

  var _count = 0;

  /// A client that keeps the cookies [of] a user, or cookies of its own.
  http.Client client([Cookies? of]) {
    final cookies = of ?? Cookies();
    return FakeNetwork(fallback: (request) => _respond(request, cookies));
  }

  /// Signs [user] in with [cookies], without a request.
  void signIn(String user, Cookies cookies) {
    sessions[++_count] = user;
    cookies.session = _count;
  }

  Future<FakeResponse> _respond(
    http.BaseRequest request,
    Cookies cookies,
  ) async {
    if (request.url.path.startsWith('/session')) {
      return _session(request as http.Request, cookies);
    }
    final by = sessions[cookies.session];
    sent.add('$by ${request.method} ${request.url.path}');
    if (request.url.path.startsWith('/slow')) await answer.future;
    return FakeResponse.ok('of $by', headers: {'cache-control': 'max-age=600'});
  }

  Future<FakeResponse> _session(http.Request request, Cookies cookies) async {
    await onSession?.call(request);
    if (isDown) throw http.ClientException('Down', request.url);
    final how = request.method == 'GET' ? null : fails;
    if (how != null) fails = null;
    if (how == 'before') return FakeResponse(503);
    if (how == 'late') {
      comesLate = () => signIn(request.body, cookies);
      throw http.ClientException('No answer', request.url);
    }
    final user = sessions[cookies.session];
    var status = 200;
    switch ((request.method, request.url.path)) {
      case ('POST', '/session/renew') when cookies.renews:
        signIn('A', cookies);
      case ('POST', '/session/renew'):
        status = 401;
      case ('POST', _):
        signIn(request.body, cookies);
      case ('DELETE', _) when user != null:
        sessions.remove(cookies.session);
      default:
        if (user == null) status = 401;
    }
    if (how == 'after') throw http.ClientException('Reset', request.url);
    return FakeResponse(
      status,
      body: utf8.encode(user ?? ''),
      headers: {'content-type': 'text/plain; charset=utf-8'},
    );
  }
}
