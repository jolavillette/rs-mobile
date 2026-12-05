import 'package:flutter/foundation.dart';

/// Times the steps from the login button to a loaded home screen, as
/// "LOGIN-TIMING app <step> <ms> ms" lines in the log. Steps outside a login
/// (before start() or after end()) print nothing.
class LoginTiming {
  static Stopwatch? _watch;
  static int _lastMs = 0;

  static void start() {
    _watch = Stopwatch()..start();
    _lastMs = 0;
  }

  static void step(String name) {
    final watch = _watch;
    if (watch == null) return;
    final nowMs = watch.elapsedMilliseconds;
    debugPrint('LOGIN-TIMING app $name ${nowMs - _lastMs} ms');
    _lastMs = nowMs;
  }

  static void end(String name) {
    final watch = _watch;
    if (watch == null) return;
    step(name);
    debugPrint('LOGIN-TIMING app total ${watch.elapsedMilliseconds} ms');
    _watch = null;
  }
}
