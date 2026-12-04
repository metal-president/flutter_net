// The hook through which net_cache reports the slices of its work, kept
// out of its public API: only this benchmark, in the same repository, uses
// it.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
import 'package:net_cache/src/slices.dart' as slices;

/// The function that receives the length of each slice, in microseconds,
/// or null.
void Function(int microseconds)? get sliceObserver => slices.debugSliceObserver;

set sliceObserver(void Function(int microseconds)? observer) =>
    slices.debugSliceObserver = observer;
