// A removeWhere with forSignOut keeps its test for the authorized requests
// that began before the call, and lets it go with the last of them: also
// while the app keeps the response of one, or of one made earlier.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Makes the VM collect garbage, also what lived for a while.
Future<void> _collect() async {
  for (var round = 0; round < 6; round++) {
    final probe = WeakReference(Object());
    var keep = <Object>[];
    for (var i = 0; i < 400 && probe.target != null; i++) {
      keep.add(Uint8List(1 << 20));
      if (keep.length > 64) keep = <Object>[];
      if (i % 16 == 0) await Future<void>.delayed(Duration.zero);
    }
    keep = <Object>[];
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// How the request whose response the app keeps is answered.
enum _Answer {
  store('a request answered from the store'),
  network('a download'),
  notModified('a request answered by a 304'),
  notModifiedRange('a request for a part answered by a 304'),
  replacedRange('a request for a part of a stale response'),
  gone('a request whose stored response was gone, and that started over'),
  ended('a request for a stored response that a sign-out ended'),
  failed('a request that failed');

  const _Answer(this.what);

  final String what;

  bool get ranged => name.endsWith('Range');

  /// Whether the server confirms the stored response.
  bool get confirms =>
      name.startsWith('notModified') || this == gone || this == ended;

  /// Whether the app gets no response.
  bool get fails => this == failed || this == ended;
}

void main() {
  /// Calls removeWhere five times, each with a test that holds the user who
  /// signs out, and returns those users.
  Future<List<WeakReference<Object>>> signOuts(NetCache cache) async {
    final held = <WeakReference<Object>>[];
    Future<void> signOut() {
      final user = Object();
      held.add(WeakReference(user));
      return cache.removeWhere(
        (entry) => identical(entry, user),
        forSignOut: true,
      );
    }

    for (var i = 0; i < 5; i++) {
      await signOut();
    }
    return held;
  }

  for (final answer in _Answer.values) {
    for (final keeps in [if (!answer.fails) 'response', 'abortTrigger']) {
      test('the test is let go while the app keeps the $keeps of '
          '${answer.what}', () async {
        final h = Harness(isAuthorized: (_) => true);
        addTearDown(h.close);
        Completer<void>? arrives;
        h.serve((request) async {
          await arrives?.future;
          if (answer == _Answer.failed && arrives != null) {
            throw http.ClientException('no network');
          }
          final notModified =
              answer.confirms && request.headers['if-none-match'] != null;
          return FakeResponse(
            notModified ? 304 : 200,
            body: notModified ? null : 'body',
            headers: {
              'date': httpDate(h.clock.now()),
              'etag': '"1"',
              'cache-control': 'max-age=600',
            },
          );
        });
        if (answer != _Answer.network && answer != _Answer.failed) {
          await h.get();
          await h.cache.flush();
        }
        if (answer != _Answer.store) {
          h.clock.advance(const Duration(minutes: 11));
          arrives = Completer<void>();
        }
        final request = http.Request('GET', uri);
        if (answer.ranged) request.headers['range'] = 'bytes=0-1';
        final abort = Completer<void>();
        final asked = h.cache.send(
          request,
          abortTrigger: keeps == 'abortTrigger' ? abort.future : null,
          maxRetries: 0,
        );
        if (answer.fails) asked.ignore();
        // The sign-outs come while it waits for its answer (but one that
        // would return a stored response then ends), and after it.
        await settle();
        final held = answer.confirms && answer != _Answer.ended
            ? <WeakReference<Object>>[]
            : await signOuts(h.cache);
        if (answer == _Answer.gone) await h.cache.store.clear();
        arrives?.complete();
        CachedStreamedResponse? kept;
        if (answer.fails) {
          await expectLater(
            asked,
            throwsA(
              answer == _Answer.ended
                  ? isA<NetCacheCancelledException>()
                  : isA<NetCacheNetworkException>(),
            ),
          );
          arrives = null;
        } else {
          kept = await asked;
          expect(kept.statusCode, answer.ranged ? 206 : 200);
          await kept.stream.drain<void>();
        }
        await h.cache.flush();
        if (keeps == 'abortTrigger') kept = null;
        held.addAll(await signOuts(h.cache));
        // Also what the request after them holds.
        await h.get();
        await h.cache.flush();
        await _collect();
        expect(held.where((user) => user.target != null), isEmpty);
        expect(kept?.statusCode, isNot(500));
        expect(abort.isCompleted, isFalse);
      });
    }
  }
}
