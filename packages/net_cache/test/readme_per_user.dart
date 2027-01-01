// An app with a cache for each user, whose HTTP client keeps the cookies (see
// readme_per_user_test.dart).
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';

/// Holds a directory for each user, and nothing else.
final users = Directory('/path/to/cache/users');

/// The session at the server: who is signed in (GET), signs a user in (POST),
/// and ends it (DELETE).
final session = Uri.parse('https://example.com/session');

/// A name that is safe for a file, whatever the id of the [user] is. The one
/// for nobody (null) is the name of no user.
String nameOf(String? user) =>
    user == null ? 'nobody' : '${sha256.convert(utf8.encode(user))}';

/// The client of [cache], which keeps the cookies of its user alone. The
/// requests to [session] use it without the cache.
var client = http.Client();

NetCache openCache(String? user) => NetCache(
  client: client,
  store: DiskStore(
    Directory('${users.path}/${nameOf(user)}'),
    maxBytes: 100 * 1024 * 1024,
    onError: onError,
  ),
  isAuthorized: (_) => true,
  onError: onError,
);

/// Who is signed in, as the app has noted it for its next start (null: nobody).
String? noted;

/// Notes [user] where it outlasts the app: returns once it is written.
Future<void> note(String? user) async {
  await writeNote();
  noted = user;
}

/// Throws when the note cannot be written.
Future<void> Function() writeNote = () =>
    Future<void>.delayed(const Duration(milliseconds: 1));

/// The cache for every request, and whose it is (null: nobody is signed in).
var cache = openCache(null);
String? cacheUser;

/// Whether the last clear left something: see "When a sign-out is not done".
var incomplete = false;

void onError(Object error, StackTrace stackTrace) {
  if (error is NetCacheStoreException && error.incompleteClear != null) {
    incomplete = true;
  }
}

/// The user who is signed in at the server with the cookies of [client], or null
/// for nobody. Throws when the server does not say.
Future<String?> whoIsSignedIn() async {
  final response = await client.get(session);
  if (response.statusCode == 200) return response.body;
  if (response.statusCode != 401) throw http.ClientException('No answer');
  // It has not ended when the app can still renew it, with a refresh token.
  final renewed = await client.post(session.resolve('session/renew'));
  if (renewed.statusCode == 401) return null;
  final again = await client.get(session);
  if (again.statusCode == 200) return again.body;
  throw http.ClientException('No answer');
}

/// Ends the session. Returns whether nobody is signed in any more.
Future<bool> sessionEnded() async {
  try {
    if ((await client.delete(session)).statusCode == 200) return true;
  } catch (_) {
    // It can have worked all the same.
  }
  try {
    return await whoIsSignedIn() == null;
  } catch (_) {
    return false;
  }
}

/// Call it at a sign-out, and when the app starts and no user is signed in.
/// Returns whether the next user can sign in: when not, call it again.
Future<bool> signOut() => inTurn(() async {
  if (!await sessionEnded()) return false;
  if (!await cleared()) {
    if (await (cache.store as DiskStore).isDiskAvailable()) return false;
    // The store could not open its directory, and does not try again.
    await closeCache();
    if (!await cleared()) return false;
  }
  await closeCache();
  client = http.Client();
  await goOnWith(null);
  return true;
});

/// Clears [cache], also the files that its getFile returned. Returns whether
/// nothing is left.
Future<bool> cleared() async {
  if (isClosed) reopenCache(cacheUser);
  incomplete = false;
  try {
    await cache.clear();
  } catch (_) {
    return false;
  }
  return !incomplete;
}

/// Signs [user] in: call it once [signOut] has returned true, or when the
/// session of the user before has ended without one. Returns who is signed in
/// then. Throws when the server does not say: call [goOn] later.
Future<String?> signIn(String user) => inTurn(() async {
  // The app can end before it learns who is signed in. When this cannot be
  // written, no request is sent.
  await note(null);
  // Ends the requests of the user before, also those that wait.
  await closeCache();
  // It gets the cookies of the answer.
  client = http.Client();
  try {
    final response = await client.post(session, body: user);
    if (response.statusCode == 200) return await goOnWith(user);
  } on http.ClientException {
    // It can have worked all the same.
  }
  return goOnWithWhoIsSignedIn();
});

/// Call it after a [signIn] that threw, until it does not throw.
Future<String?> goOn() => inTurn(goOnWithWhoIsSignedIn);

/// Asks the server who is signed in, and goes on with the cache of that user.
Future<String?> goOnWithWhoIsSignedIn() async {
  final user = await whoIsSignedIn();
  // The answer to a sign-in can still come: it gives its cookies to the client
  // that nobody uses any more.
  if (user == null) client = http.Client();
  return goOnWith(user);
}

/// Call it when the app starts with a user who is signed in, as the app noted
/// (it can be offline): before the first request of that [user].
Future<void> signedIn(String user) => inTurn(() async {
  if (user != cacheUser) await closeCache();
  await goOnWith(user);
});

/// The last of the calls above: each one waits for the one before it.
Future<void> last = Future.value();

Future<T> inTurn<T>(Future<T> Function() call) {
  final result = last.then((_) => call());
  last = result.then((_) {}, onError: (_) {});
  return result;
}

Future<String?> goOnWith(String? user) async {
  await note(user);
  if (isClosed) reopenCache(user);
  await deleteOthers(user);
  return user;
}

void reopenCache(String? user) {
  cache = openCache(user);
  cacheUser = user;
  isClosed = false;
}

/// Whether [cache] is closed: another one takes its place.
var isClosed = false;

/// Closes [cache]. One whose close throws has closed all the same.
Future<void> closeCache() async {
  isClosed = true;
  try {
    await cache.close();
  } catch (_) {}
}

/// Deletes what is left of other users than [user] (one who did not sign out,
/// for example), and the directory that all users shared in earlier versions
/// of the app.
Future<void> deleteOthers(String? user) async {
  final directories = [
    Directory('/path/to/cache/net_cache'),
    ...await users.list().handleError((_) {}).toList(),
  ];
  for (final directory in directories) {
    if (directory.path.endsWith(nameOf(user))) continue;
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // None is there, or it is in use: the next call tries again.
    }
  }
}
