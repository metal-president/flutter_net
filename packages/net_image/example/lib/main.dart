import 'package:material_ui/material_ui.dart';
import 'package:net_image/net_image.dart';

void main() {
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'net_image',
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      home: NetImageDefaults(
        data: NetImageDefaultsData(
          placeholder: const ColoredBox(color: Color(0x11000000)),
          errorBuilder: (context, error, retry) => Center(
            child: IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Retry',
              onPressed: retry,
            ),
          ),
        ),
        child: const GalleryPage(),
      ),
    );
  }
}

String photoUrl(int id, {int width = 1200, int height = 800}) =>
    'https://picsum.photos/id/$id/$width/$height';

class GalleryPage extends StatelessWidget {
  const GalleryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('net_image'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Clear the cache',
            onPressed: () => NetImage.clearAll(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => NetImage.retryAll(),
        child: GridView.builder(
          padding: const EdgeInsets.all(4),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 160,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
          ),
          itemCount: 200,
          itemBuilder: (context, index) => GestureDetector(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => DetailPage(id: index)),
            ),
            child: Hero(
              tag: index,
              child: NetImage(
                photoUrl(index),
                fit: BoxFit.cover,
                semanticLabel: 'Photo $index',
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class DetailPage extends StatelessWidget {
  const DetailPage({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Photo $id')),
      body: Column(
        children: [
          Expanded(
            child: Hero(
              tag: id,
              child: NetImage(
                photoUrl(id),
                fit: BoxFit.contain,
                loadingBuilder: (context, progress) => Center(
                  child: CircularProgressIndicator(value: progress.fraction),
                ),
                onLoad: (info) => debugPrint('Photo $id from ${info.source}'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: FilledButton.tonal(
              onPressed: () => NetImage.refresh(photoUrl(id)),
              child: const Text('Check for a new version'),
            ),
          ),
        ],
      ),
    );
  }
}
