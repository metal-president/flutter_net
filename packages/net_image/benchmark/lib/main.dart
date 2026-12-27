// Runs the BlurHash benchmarks on a device and shows the results.
//
//     flutter run --profile
//
// Use profile mode (AOT, as in a release app) for numbers to publish; debug
// mode is much slower. The results are also printed as JSON.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'benchmarks.dart';
import 'restart.dart';

Future<void> main() async {
  // A run of the benchmark of the images shown after a restart, which
  // bin/restart.dart starts.
  if (await runRestartBenchmarkIfAsked()) return;
  runApp(const BenchmarkApp());
}

class BenchmarkApp extends StatelessWidget {
  const BenchmarkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'net_image benchmarks',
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

  Future<void> _run() async {
    setState(() {
      _results.clear();
      _running = true;
    });
    // Let the button show that it runs before the benchmarks block.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final results = runBenchmarks(quick: _quick);
    if (!mounted) return;
    setState(() {
      _results.addAll(results);
      _running = false;
    });
    debugPrint(_json());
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
        title: const Text('net_image benchmarks'),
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
            title: const Text('Quick (fewer repetitions)'),
            value: _quick,
            onChanged: _running
                ? null
                : (value) => setState(() => _quick = value),
          ),
          FilledButton(
            onPressed: _running ? null : _run,
            child: Text(_running ? 'Running' : 'Run'),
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
