// The rules of a sign-out (see sign_out_rules.dart) with a store in
// memory.
import 'package:net_cache/net_cache.dart';

import 'sign_out_rules.dart';

final class _Memory extends RulesPlatform {
  @override
  String get name => 'MemoryStore';

  @override
  bool get layered => false;

  @override
  CacheStore open() => MemoryStore(maxBytes: 16 << 20);
}

void main() => defineSignOutRules(_Memory());
