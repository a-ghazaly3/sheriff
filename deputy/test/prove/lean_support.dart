import 'dart:io';

import 'package:path/path.dart' as p;

/// Why a test that runs Lean is skipped, or false when `lake` is on `PATH`.
///
/// Those tests carry the `lean` tag. CI's `proofs` job installs Lean and
/// runs them; other jobs run `dart test -x lean`.
final Object leanSkip = _onPath('lake')
    ? false
    : 'needs Lean: install elan (`brew install elan-init`) so `lake` is on '
          'PATH';

/// Whether [tool] is on `PATH`. Running it isn't a test: outside a project
/// with a `lean-toolchain`, elan's `lake` fails without a default toolchain.
bool _onPath(String tool) {
  final separator = Platform.isWindows ? ';' : ':';
  final names = Platform.isWindows ? ['$tool.exe'] : [tool];
  return (Platform.environment['PATH'] ?? '')
      .split(separator)
      .where((d) => d.isNotEmpty)
      .any((d) => names.any((n) => File(p.join(d, n)).existsSync()));
}
