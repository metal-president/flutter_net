// An app with a cache for each user, that shows its images with this package
// (see readme_sign_out_io_test.dart).
// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_image/net_image.dart';

/// Holds a directory for each user, and nothing else.
final users = Directory('/path/to/cache/users');

/// A name that is safe for a file, whatever the id of the [user] is. The one
/// for nobody (null) is the name of no user.
String nameOf(String? user) =>
    user == null ? 'nobody' : '${sha256.convert(utf8.encode(user))}';

/// The client of both caches, which keeps the cookies of their user alone.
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

/// The one of the images that are kept in memory alone.
NetCache openMemoryCache() =>
    NetCache(client: client, isAuthorized: (_) => true);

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

/// Call it when the server has confirmed that the session of the user has ended,
/// and when the app starts and no user is signed in. Returns whether the next
/// user can sign in: when not, call it again. (See readme_per_user.dart in
/// net_cache for the requests to the server.)
Future<bool> signOut() => inTurn(() async {
  if (!await cleared()) {
    if (await NetImage.isDiskAvailable(cache: cache)) return false;
    // The store could not open its directory, and does not try again.
    await closeCaches();
    openCaches(cacheUser);
    if (!await cleared()) return false;
  }
  await changeTo(null);
  return true;
});

/// Clears the caches, also the files that their getFile returned. Returns
/// whether nothing is left.
Future<bool> cleared() async {
  incomplete = false;
  try {
    await cache.clear();
    await NetImage.memoryCache.clear();
  } catch (_) {
    return false;
  }
  return !incomplete;
}

/// Signs a user in with [request], which gets the client for it, and returns the
/// user who is signed in then (null: nobody). Call it once [signOut] has
/// returned true, or when the session of the user before has ended without one.
Future<void> signIn(Future<String?> Function(http.Client client) request) =>
    inTurn(() async {
      // Ends the requests of the user before, also those that wait.
      await closeCaches();
      // It gets the cookies of the answer.
      final next = http.Client();
      final user = await request(next);
      // An answer that still comes gives its cookies to a client that nobody
      // uses.
      await changeTo(user, user == null ? null : next);
    });

/// Call it when the app starts with a user who is signed in: before the first
/// request of that [user].
Future<void> signedIn(String user) => inTurn(() => changeTo(user, client));

/// The last of the calls above: each one waits for the one before it.
Future<void> last = Future.value();

Future<T> inTurn<T>(Future<T> Function() call) {
  final result = last.then((_) => call());
  last = result.then((_) {}, onError: (_) {});
  return result;
}

/// Goes on with the caches of [user], whose cookies [next] has.
Future<void> changeTo(String? user, [http.Client? next]) async {
  await closeCaches();
  client = next ?? http.Client();
  openCaches(user);
  try {
    // The images that are decoded, and those on the screen, which load again.
    await NetImage.clearAll(cache: NetImage.memoryCache);
  } catch (_) {
    // They are no longer decoded in any case.
  }
  await deleteOthers(user);
}

/// The app goes on with these, and starts with those of nobody.
void openCaches(String? user) {
  NetImage.defaultCache = cache = openCache(user);
  NetImage.memoryCache = openMemoryCache();
  cacheUser = user;
}

/// Closes both caches. One whose close throws has closed all the same.
Future<void> closeCaches() async {
  for (final cache in [cache, NetImage.memoryCache]) {
    try {
      await cache.close();
    } catch (_) {}
  }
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
