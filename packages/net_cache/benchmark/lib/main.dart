// Runs the disk store benchmarks on a device and shows the results.
//
//     flutter run --profile
//
// Use profile mode (AOT, as in a release app) for numbers to publish; debug
// mode is much slower. The results are also printed as JSON, in numbered
// parts to join, which `bin/compare.dart` reads.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'benchmarks.dart';

void main() {
  runApp(const BenchmarkApp());
}

class BenchmarkApp extends StatelessWidget {
  const BenchmarkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'net_cache benchmarks',
      home: BenchmarkPage(),
    );
  }
}

class BenchmarkPage extends StatefulWidget {
  const BenchmarkPage({super.key});

  @override
  State<BenchmarkPage> createState() => _BenchmarkPageState();
}

class _BenchmarkPageState extends State<BenchmarkPage> {
  final _results = <BenchmarkResult>[];
  var _quick = false;
  var _running = false;
  String? _step;
  Object? _error;

  Future<void> _run() async {
    setState(() {
      _results.clear();
      _running = true;
      _error = null;
    });
    final root = await Directory.systemTemp.createTemp('net_cache_benchmark');
    try {
      await DiskStoreBenchmark(
        root: root,
        quick: _quick,
        onResult: (result) => setState(() => _results.add(result)),
        onProgress: (step) => setState(() => _step = step),
      ).run();
      _printJson();
    } on Object catch (error) {
      setState(() => _error = error);
    } finally {
      await root.delete(recursive: true);
      if (mounted) {
        setState(() {
          _running = false;
          _step = null;
        });
      }
    }
  }

  /// Prints the results as JSON, in numbered parts: Android cuts a line
  /// of the log after about 1000 characters.
  void _printJson() {
    const size = 800;
    final json = _json();
    final parts = (json.length + size - 1) ~/ size;
    for (var i = 0; i < parts; i++) {
      final end = min(json.length, (i + 1) * size);
      debugPrint('JSON ${i + 1}/$parts ${json.substring(i * size, end)}');
    }
  }

  String _json() => jsonEncode({
    'os': Platform.operatingSystem,
    'osVersion': Platform.operatingSystemVersion,
    'cpus': Platform.numberOfProcessors,
    'dart': Platform.version.split(' ').first,
    'aot': const bool.fromEnvironment('dart.vm.product') || kProfileMode,
    'quick': _quick,
    'results': [for (final r in _results) r.toJson()],
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('net_cache benchmarks'),
        actions: [
          IconButton(
            tooltip: 'Copy the results as JSON',
            icon: const Icon(Icons.copy),
            onPressed: _results.isEmpty || _running
                ? null
                : () => Clipboard.setData(ClipboardData(text: _json())),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (kDebugMode)
            Text(
              'Debug mode is much slower: use flutter run --profile.',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          SwitchListTile(
            title: const Text('Quick (fewer and smaller entries)'),
            value: _quick,
            onChanged: _running
                ? null
                : (value) => setState(() => _quick = value),
          ),
          FilledButton(
            onPressed: _running ? null : _run,
            child: Text(_running ? 'Running: ${_step ?? ''}' : 'Run'),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                '$_error',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          const SizedBox(height: 16),
          for (final result in _results)
            ListTile(
              dense: true,
              title: Text(result.name),
              trailing: Text(
                '${format(result.value)} ${result.unit}',
                style: result.overLimit
                    ? TextStyle(
                        color: theme.colorScheme.error,
                        fontWeight: FontWeight.bold,
                      )
                    : null,
              ),
              subtitle: result.overLimit
                  ? Text(
                      'Over the limit of ${format(result.limit!)} '
                      '${result.unit}',
                    )
                  : null,
            ),
        ],
      ),
    );
  }
}
