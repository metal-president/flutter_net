import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;
import 'package:web/web.dart' as web;

import 'svg_exception.dart';
import 'svg_limits.dart';
import 'svg_output.dart';
import 'worker/worker_version.dart';

/// The browser does not tell how much memory a worker uses.
int memoryInUse() => 0;

/// An SVG of more bytes takes much memory in its worker.
const _large = 1024 * 1024;

/// An SVG that is compiled in a web worker (`worker/svg_worker.dart`).
class SvgJob {
  SvgJob._(
    this._worker,
    this._onChecked, {
    required this._isTrusted,
    required this._isLarge,
  }) {
    _worker
      ..onmessage = ((web.MessageEvent event) => _end(event.data)).toJS
      ..onerror = ((web.Event event) {
        event.preventDefault();
        _endWorker();
      }).toJS;
  }

  /// Starts to compile [bytes], once a worker is there. Calls [onChecked]
  /// with about what the SVG needs, before it is parsed.
  static Future<SvgJob> start(
    Uint8List bytes,
    SvgTheme theme,
    void Function(SvgNeeds needs) onChecked, {
    bool isTrusted = false,
  }) async {
    final worker = await _takeWorker();
    // The copy is moved to the worker.
    final copy = Uint8List.fromList(bytes).buffer.toJS;
    final message = [
      copy,
      theme.currentColor.value.toJS,
      theme.fontSize.toJS,
      theme.xHeight.toJS,
    ].toJS;
    final job = SvgJob._(
      worker,
      onChecked,
      isTrusted: isTrusted,
      isLarge: bytes.length > _large,
    );
    worker.postMessage(message, <JSObject>[copy].toJS);
    return job;
  }

  /// The workers that wait for the next SVG.
  static final _idle = <web.Worker>[];

  /// Those that compiled a large SVG: browsers keep the memory that it took
  /// for them until they end.
  static final _used = <web.Worker>{};

  /// A worker for the next SVG: a new one in place of one of [_used].
  static Future<web.Worker> _takeWorker() async {
    if (_idle.isEmpty) return _startWorker();
    final worker = _idle.firstWhere(_used.contains, orElse: () => _idle.last);
    _idle.remove(worker);
    if (!_used.remove(worker)) return worker;
    final other = _startWorker();
    try {
      final started = await other.timeout(_replaceTime);
      worker.terminate();
      return started;
    } on Object {
      // Without a connection: the one that is there works too.
      other.then((late) => late.terminate()).ignore();
      return worker;
    }
  }

  /// Ends the workers that wait, and forgets the script of the server.
  @visibleForTesting
  static void debugReset() {
    for (final worker in _idle) {
      worker.terminate();
    }
    _idle.clear();
    _used.clear();
    _scriptOfServer = null;
  }

  final web.Worker _worker;
  final void Function(SvgNeeds needs) _onChecked;
  final bool _isTrusted;
  final bool _isLarge;
  final _result = Completer<SvgOutput?>();

  /// The compiled SVG or an error, or null when it ended without them.
  Future<SvgOutput?> get result => _result.future;

  void _end(JSAny? answer) {
    // An answer that was on its way when the time was over.
    if (_result.isCompleted) return;
    if (answer.isA<JSArray>()) {
      final [memory, work] = (answer! as JSArray<JSNumber>).toDart;
      _onChecked((memory: memory.toDartInt, work: work.toDartInt));
      return;
    }
    _idle.add(_worker);
    if (_isLarge) _used.add(_worker);
    if (answer.isA<JSString>()) {
      _result.completeError(SvgFormatException((answer! as JSString).toDart));
      return;
    }
    // A copy: with WebAssembly, reading the memory of JavaScript is slow.
    final compiled = (answer! as JSArrayBuffer).toDart.asUint8List();
    _result.complete(
      Future.sync(
        () => countOutput(Uint8List.fromList(compiled), isTrusted: _isTrusted),
      ),
    );
  }

  /// Ends the worker, also in the middle of a loop. Once this SVG ended, the
  /// worker can be that of another one.
  void stop() {
    if (!_result.isCompleted) _endWorker();
  }

  void _endWorker() {
    _worker.terminate();
    _idle.remove(_worker);
    _used.remove(_worker);
    if (!_result.isCompleted) _result.complete(null);
  }
}

const _asset = 'packages/net_svg/src/worker/svg_worker.js';

/// The compiled worker in the package, an asset that is only in web builds.
@visibleForTesting
String debugSvgWorker = _asset;

/// Starts a worker from the assets of the app.
Future<web.Worker> _startWorker() async {
  // `flutter test` has no assets on the web, but serves the packages, from
  // the root also for tests in a subfolder.
  final isTest = identical(
    ui_web.TestEnvironment.instance,
    const ui_web.TestEnvironment.flutterTester(),
  );
  final script = isTest
      ? '/$debugSvgWorker'
      : ui_web.assetManager.getAssetUrl(_asset);
  // Another URL for each version: the browser can have the script of the one
  // before.
  final url = '$script?v=$workerVersion';
  Object reason;
  try {
    return await _startFrom(url);
  } on Object catch (error) {
    reason = error;
  }
  // The browser can have the script of another version for this URL, from when
  // the server was updated.
  if (reason == _anotherVersion) {
    final script = _scriptOfServer ??= _fetchScript(url, cache: 'reload');
    web.Blob? blob;
    try {
      blob = await script;
    } on _Missing {
      // The first reason tells more.
    } on Object catch (error) {
      // The next SVG asks the server again: it can answer then.
      if (identical(_scriptOfServer, script)) _scriptOfServer = null;
      reason = error;
    }
    if (blob != null) {
      try {
        return await _startFrom(url, script: blob);
      } on Object {
        // The first reason tells more.
      }
    }
  }
  throw SvgWorkerException(
    'The worker that parses SVG did not start ($reason). See "On the web" '
    'in the README of net_svg',
    needsReload: reason == _anotherVersion || reason is _Missing,
  );
}

/// The script that the server had when the browser had that of another version.
/// The page asks for it only once, for all SVG files: when that did not help,
/// it must be loaded again. Only when the server gave none, it is asked again.
Future<web.Blob>? _scriptOfServer;

/// Starts a worker from the [script] at [url], which is read when it is needed.
Future<web.Worker> _startFrom(String url, {web.Blob? script}) async {
  try {
    return await _load(url);
  } on Object catch (error) {
    if (error == _anotherVersion) rethrow;
  }
  // Assets from another origin, or without the headers that an isolated page
  // needs: a worker from a `blob:` URL has the origin and the headers of the
  // page.
  script ??= await _fetchScript(url, cache: 'default');
  final blob = web.URL.createObjectURL(script);
  try {
    return await _load(blob);
  } finally {
    web.URL.revokeObjectURL(blob);
  }
}

Future<web.Blob> _fetchScript(String url, {required String cache}) async {
  final response = await web.window
      .fetch(url.toJS, web.RequestInit(cache: cache))
      .toDart
      .timeout(_loadTime);
  final status = response.status;
  if (status == 404 || status == 410) throw _Missing('HTTP $status');
  if (!response.ok) throw StateError('HTTP $status');
  // Some servers send the page of the app for a file that they do not have.
  if (response.headers.get('content-type')?.contains('html') ?? false) {
    throw const _Missing('HTML instead of it');
  }
  return response.blob().toDart.timeout(_loadTime);
}

/// The server does not have the script: the name can have been another one
/// before an update of the app (`flutter build web --web-content-hash`).
class _Missing {
  const _Missing(this._answer);

  final String _answer;

  @override
  String toString() => _answer;
}

/// The time for each step of loading a worker. Other SVG files wait for it.
const _loadTime = Duration(seconds: 30);

/// The time to start a worker in place of one that still works.
const _replaceTime = Duration(seconds: 5);

/// Why a worker of another version is not used.
const _anotherVersion = 'another version: reload the page';

/// Starts the worker at [url], and waits until it says that it runs, and is of
/// the version of the page.
Future<web.Worker> _load(String url) async {
  final started = Completer<void>();
  final worker = web.Worker(_policy?.createScriptURL(url, null) ?? url.toJS);
  worker
    ..onmessage = ((web.MessageEvent event) {
      if (started.isCompleted) return;
      final data = event.data;
      if (data.isA<JSString>() && (data! as JSString).toDart == workerVersion) {
        started.complete();
      } else {
        started.completeError(_anotherVersion);
      }
    }).toJS
    ..onerror = ((web.Event event) {
      event.preventDefault();
      if (!started.isCompleted) started.completeError(StateError('blocked'));
    }).toJS;
  try {
    await started.future.timeout(_loadTime);
    return worker;
  } on Object {
    worker.terminate();
    rethrow;
  }
}

/// Allows the URL of the worker on a page with Trusted Types
/// (`require-trusted-types-for`).
final _policy = _createPolicy();

web.TrustedTypePolicy? _createPolicy() {
  if (!web.window.hasProperty('trustedTypes'.toJS).toDart) return null;
  try {
    return web.window.trustedTypes.createPolicy(
      'net_svg',
      web.TrustedTypePolicyOptions(
        createScriptURL: ((String url, JSAny? _) => url).toJS,
      ),
    );
  } on Object {
    // The page does not allow this policy. It can have a default one.
    return null;
  }
}
