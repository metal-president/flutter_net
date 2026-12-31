import 'dart:typed_data';

import 'svg_exception.dart';

/// The size without compression that the gzip [bytes] state at their end, or
/// null when they are too short for it.
///
/// It is only what the sender says: `gunzip` stops there.
int? statedSize(Uint8List bytes) {
  // A 10-byte header and an 8-byte trailer at least.
  if (bytes.length < 18) return null;
  return ByteData.sublistView(
    bytes,
    bytes.length - 4,
  ).getUint32(0, Endian.little);
}

/// The error when the size is not the one that the bytes state.
const wrongSize = SvgFormatException(
  'The compressed SVG does not have the size that it states: it is cut off '
  'or damaged',
);
