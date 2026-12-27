// A response from the network that is cancelled before its body is read
// gives its connection back: the client closes it. The http package before
// 1.7.0 left it open (its client did not listen to the body that it was
// told to stop), so this also guards the lower bound of http.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:net_cache/src/network.dart';
import 'package:test/test.dart';

void main() {
  test('a response cancelled before its body is read closes its '
      'connection', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final closed = Completer<void>();
    final sockets = <Socket>[];
    addTearDown(() {
      for (final socket in sockets) {
        socket.destroy();
      }
    });
    server.listen((socket) {
      sockets.add(socket);
      final head = <int>[];
      var answered = false;
      void ended() {
        if (!closed.isCompleted) closed.complete();
      }

      socket.listen(
        (data) {
          if (answered) return;
          head.addAll(data);
          if (!latin1.decode(head).contains('\r\n\r\n')) return;
          answered = true;
          // A part of the body; the rest is held back.
          socket
            ..add(
              latin1.encode(
                'HTTP/1.1 200 OK\r\ncontent-length: 1000000\r\n\r\n',
              ),
            )
            ..add(List<int>.filled(64 * 1024, 1));
        },
        onDone: ended,
        onError: (Object _) => ended(),
      );
    });
    final client = http.Client();
    addTearDown(client.close);
    final url = Uri.parse('http://127.0.0.1:${server.port}/a');
    final response = await fetchFromNetwork(
      client: client,
      build: (trigger) =>
          http.AbortableRequest('GET', url, abortTrigger: trigger),
      url: url,
      replayable: false,
      settings: const NetworkSettings(
        responseTimeout: Duration(seconds: 30),
        idleTimeout: Duration(seconds: 30),
        retry: RetryOptions.none,
      ),
      limiter: ConcurrencyLimiter(maxPerHost: 6, maxTotal: 12),
      clock: DateTime.now,
      random: Random(1),
    );

    response.cancel();

    // The client closes it at once; the limit only ends a run that fails.
    await closed.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => fail('The connection stayed open'),
    );
  });
}
