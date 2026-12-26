// Every test of this package runs where a request that reaches no fake
// client (one through a default cache that a test did not replace, for
// example) fails at once instead of going to the network: on the VM, real
// connections are refused; in the browser, the client of
// `NetImage.configure` answers each request of `NetImage`'s own client
// with 400, or gives it to the `FakeNetImage` when one is set (see
// no_network_web.dart). A `NetCache` that a test makes needs a fake
// client of its own there.
import 'dart:async';

import 'no_network_io.dart' if (dart.library.js_interop) 'no_network_web.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) =>
    withoutNetwork(testMain);
