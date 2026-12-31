import 'package:web/web.dart' as web;

// The one in the README: readme_test.dart compares them.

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
