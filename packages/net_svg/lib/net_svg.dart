/// SVG images for `net_image`: register [svgFormat] once, and `NetImage`
/// and `NetImageProvider` show SVG responses.
///
/// ```dart
/// void main() {
///   NetImage.configure(formats: [svgFormat]);
///   runApp(const MyApp());
/// }
/// ```
library;

export 'src/svg_exception.dart' show SvgFormatException, SvgWorkerException;
export 'src/svg_format.dart';
