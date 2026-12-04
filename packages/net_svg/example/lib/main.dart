import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:net_image/net_image.dart';
import 'package:net_svg/net_svg.dart';

/// An SVG stored under a URL with `NetImage.put`, so that the example
/// works without an SVG server. Images from a server work the same way.
const badgeUrl = 'https://example.com/badge.svg';

const badge = '''
<svg xmlns="http://www.w3.org/2000/svg" width="96" height="96" viewBox="0 0 96 96">
  <circle cx="48" cy="48" r="44" fill="#3f51b5"/>
  <path d="M28 50 l14 14 l26 -30" fill="none" stroke="#ffffff"
        stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
''';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  NetImage.configure(formats: [svgFormat]);
  await NetImage.put(
    badgeUrl,
    utf8.encode(badge),
    freshFor: const Duration(days: 1),
    contentType: 'image/svg+xml',
  );
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'net_svg',
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      home: const ExamplePage(),
    );
  }
}

class ExamplePage extends StatelessWidget {
  const ExamplePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('net_svg')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('One widget for SVG and other images:'),
          const SizedBox(height: 8),
          Row(
            children: [
              NetImage(
                badgeUrl,
                width: 96,
                height: 96,
                onLoad: (info) => debugPrint('badge: ${info.format}'),
              ),
              const SizedBox(width: 16),
              const NetImage(
                'https://picsum.photos/id/10/192/192',
                width: 96,
                height: 96,
                fit: BoxFit.cover,
              ),
            ],
          ),
          const SizedBox(height: 24),
          const Text('Tinted with color:'),
          const SizedBox(height: 8),
          const Align(
            alignment: Alignment.centerLeft,
            child: NetImage(badgeUrl, width: 48, color: Colors.teal),
          ),
          const SizedBox(height: 24),
          const Text('Rasterized for a DecorationImage:'),
          const SizedBox(height: 8),
          Container(
            height: 120,
            decoration: BoxDecoration(
              image: DecorationImage(
                image: NetImage.provider(
                  badgeUrl,
                  resize: const NetImageResize.exact(width: 240),
                ),
                repeat: ImageRepeat.repeatX,
                alignment: Alignment.centerLeft,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
