// The rules of a sign-out (see sign_out_rules.dart) with an
// IndexedDbStore.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'sign_out_rules.dart';

var _counter = 0;

final class _IndexedDb extends RulesPlatform {
  late String _name;

  @override
  String get name => 'IndexedDbStore';

  @override
  bool get persists => true;

  @override
  bool get showsAKill => true;

  @override
  bool get hasTabs => true;

  @override
  bool get scans => true;

  @override
  Future<void> setUp() async {
    _name =
        'net_cache_rules_${DateTime.now().microsecondsSinceEpoch}_'
        '${_counter++}';
  }

  @override
  CacheStore open() => IndexedDbStore(name: _name, maxBytes: 16 << 20);

  /// A database holds what its transactions wrote: a store that opens it
  /// now finds what an app that is killed now finds at its next start.
  @override
  Future<CacheStore> afterKill() async => open();

  @override
  CacheStore beside() => open();

  @override
  Future<List<String>> holding(String text) async {
    final opened = Completer<web.IDBDatabase>();
    final opening = web.window.indexedDB.open(_name);
    opening
      ..onsuccess = (web.Event _) {
        opened.complete(opening.result! as web.IDBDatabase);
      }.toJS
      ..onerror = (web.Event _) {
        opened.completeError(StateError('The database did not open'));
      }.toJS;
    final db = await opened.future;
    try {
      final found = <String>[];
      final names = db.objectStoreNames;
      for (var i = 0; i < names.length; i++) {
        final objectStore = names.item(i)!;
        final read = Completer<JSArray<JSAny?>>();
        final request = db
            .transaction(objectStore.toJS, 'readonly')
            .objectStore(objectStore)
            .getAll();
        request
          ..onsuccess = (web.Event _) {
            read.complete(request.result! as JSArray<JSAny?>);
          }.toJS
          ..onerror = (web.Event _) {
            read.completeError(StateError('The records could not be read'));
          }.toJS;
        for (final value in (await read.future).toDart) {
          final bytes = (value! as JSArrayBuffer).toDart.asUint8List();
          if (latin1.decode(bytes).contains(text)) found.add(objectStore);
        }
      }
      return found;
    } finally {
      db.close();
    }
  }

  @override
  Future<void> tearDown() async {
    final done = Completer<void>();
    final request = web.window.indexedDB.deleteDatabase(_name);
    request
      ..onsuccess = (web.Event _) {
        done.complete();
      }.toJS
      ..onerror = (web.Event _) {
        done.complete();
      }.toJS
      ..onblocked = (web.Event _) {
        done.complete();
      }.toJS;
    await done.future;
  }
}

void main() => defineSignOutRules(_IndexedDb());
