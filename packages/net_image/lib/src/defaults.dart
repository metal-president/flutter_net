import 'package:flutter/widgets.dart';

import 'exceptions.dart';
import 'types.dart';

/// Builds the widget shown while an image loads.
typedef NetImagePlaceholderBuilder = Widget Function(BuildContext context);

/// Builds the widget shown when an image cannot be loaded. Calling [retry]
/// loads the image again.
typedef NetImageErrorBuilder = Widget Function(
  BuildContext context,
  NetImageLoadException error,
  VoidCallback retry,
);

/// Builds the widget shown while an image downloads, with its [progress].
typedef NetImageLoadingBuilder = Widget Function(
  BuildContext context,
  NetImageProgress progress,
);

/// Display settings shared by the `NetImage` widgets of an app or a
/// subtree. A value set on a `NetImage` takes precedence; a null value here
/// means "use the built-in default". Network and cache settings, which
/// exist once for the whole app, are set with `NetImage.configure`.
@immutable
final class NetImageDefaultsData {
  /// Creates settings.
  const NetImageDefaultsData({
    this.placeholder,
    this.placeholderBuilder,
    this.placeholderDelay,
    this.errorBuilder,
    this.loadingBuilder,
    this.fadeIn,
    this.fadeInDuration,
    this.fadeInCurve,
    this.resize,
    this.animate,
    this.keepOldImageOnUrlChange,
    this.webFallback,
  });

  /// The widget shown while loading.
  final Widget? placeholder;

  /// Builds the widget shown while loading; used when [placeholder] is
  /// null.
  final NetImagePlaceholderBuilder? placeholderBuilder;

  /// How long to wait before showing the placeholder (150 ms), so that an
  /// image read from the disk cache appears without a placeholder flash.
  final Duration? placeholderDelay;

  /// Builds the widget shown when loading fails.
  final NetImageErrorBuilder? errorBuilder;

  /// Builds the widget shown while downloading, with the progress; takes
  /// precedence over the placeholder once bytes arrive.
  final NetImageLoadingBuilder? loadingBuilder;

  /// When to fade in ([NetImageFadeIn.networkOnly]).
  final NetImageFadeIn? fadeIn;

  /// How long the fade-in takes (250 ms).
  final Duration? fadeInDuration;

  /// The curve of the fade-in ([Curves.easeOut]).
  final Curve? fadeInCurve;

  /// How to size decoded images ([NetImageResize.auto]).
  final NetImageResize? resize;

  /// Whether animated images play (true).
  final bool? animate;

  /// Whether the previous image stays until the new one is ready when the
  /// URL changes (false).
  final bool? keepOldImageOnUrlChange;

  /// How images are shown on the web when CORS blocks reading their bytes
  /// ([NetImageWebFallback.auto]).
  final NetImageWebFallback? webFallback;

  /// Settings where each null value of `this` takes [other]'s.
  NetImageDefaultsData merge(NetImageDefaultsData other) =>
      NetImageDefaultsData(
        placeholder: placeholder ?? other.placeholder,
        placeholderBuilder: placeholderBuilder ?? other.placeholderBuilder,
        placeholderDelay: placeholderDelay ?? other.placeholderDelay,
        errorBuilder: errorBuilder ?? other.errorBuilder,
        loadingBuilder: loadingBuilder ?? other.loadingBuilder,
        fadeIn: fadeIn ?? other.fadeIn,
        fadeInDuration: fadeInDuration ?? other.fadeInDuration,
        fadeInCurve: fadeInCurve ?? other.fadeInCurve,
        resize: resize ?? other.resize,
        animate: animate ?? other.animate,
        keepOldImageOnUrlChange:
            keepOldImageOnUrlChange ?? other.keepOldImageOnUrlChange,
        webFallback: webFallback ?? other.webFallback,
      );
}

/// Sets [NetImageDefaultsData] for the `NetImage` widgets below it. Its
/// null values fall back to `NetImage.defaults`. It replaces an enclosing
/// [NetImageDefaults]; use [NetImageDefaults.merge] to combine with it.
///
/// ```dart
/// NetImageDefaults(
///   data: NetImageDefaultsData(
///     placeholder: const ColoredBox(color: Color(0x11000000)),
///     fadeInDuration: const Duration(milliseconds: 150),
///   ),
///   child: const MyApp(),
/// )
/// ```
class NetImageDefaults extends InheritedWidget {
  /// Creates defaults for [child].
  const NetImageDefaults({required this.data, required super.child, super.key});

  /// The settings.
  final NetImageDefaultsData data;

  /// The settings of the nearest enclosing [NetImageDefaults], or null
  /// when there is none.
  static NetImageDefaultsData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NetImageDefaults>()?.data;

  @override
  bool updateShouldNotify(NetImageDefaults oldWidget) =>
      !identical(data, oldWidget.data);

  /// Wraps [child] so that [data] combines with the settings above
  /// [context].
  static Widget merge({
    required BuildContext context,
    required NetImageDefaultsData data,
    required Widget child,
  }) {
    final parent = maybeOf(context);
    return NetImageDefaults(
      data: parent == null ? data : data.merge(parent),
      child: child,
    );
  }
}
