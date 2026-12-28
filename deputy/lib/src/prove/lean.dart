/// Runs the Lean toolchain in a `proofs/` project (spec §7.4, §7.5).
library;

import 'dart:io';

import '../errors.dart';
import '../host.dart';
import 'project.dart';

/// How long each Lean tool may take before deputy stops it.
class LeanTimeouts {
  const LeanTimeouts({
    this.version = const Duration(minutes: 2),
    this.build = const Duration(minutes: 20),
    this.check = const Duration(minutes: 10),
  });

  /// `lake --version`, which may install the pinned toolchain first.
  final Duration version;

  /// `lake build`.
  final Duration build;

  /// `leanchecker` and the gate's checker.
  final Duration check;
}

/// `lake` and the tools it runs, in [project]'s directory.
///
/// Every tool runs through `lake`, which elan picks by `proofs/lean-toolchain`,
/// so the pinned toolchain is the one that runs.
class LeanTools {
  LeanTools({
    required this.processes,
    required this.project,
    this.timeouts = const LeanTimeouts(),
  });

  final ProcessRunner processes;
  final ProofsProject project;
  final LeanTimeouts timeouts;

  /// `lake --version`'s first line. Throws `lean.not_found` when `lake`
  /// isn't on `PATH`, and `tool.failed` when it fails.
  Future<String> version() async {
    final result = await _run(['--version'], timeout: timeouts.version);
    if (result.exitCode != 0) throw _failed(['--version'], result);
    return result.stdout.trim().split('\n').first;
  }

  /// `lake build [target]`. Its output holds the errors the agent fixes, so
  /// a failed build is returned, not thrown.
  Future<ProcessOutput> build([String? target]) =>
      _run(['build', ?target], timeout: timeouts.build);

  /// `lake env leanchecker <modules>`, which replays every declaration of
  /// the modules through the kernel (spec §7.4).
  Future<ProcessOutput> leanchecker(List<String> modules) =>
      _run(['env', 'leanchecker', ...modules], timeout: timeouts.check);

  /// `lake env lean --run Gate/Check.lean`, with [input] on stdin.
  Future<ProcessOutput> gateCheck(String input) => _run(
    ['env', 'lean', '--run', 'Gate/Check.lean'],
    timeout: timeouts.check,
    stdin: input,
  );

  Future<ProcessOutput> _run(
    List<String> arguments, {
    required Duration timeout,
    String? stdin,
  }) async {
    final ProcessOutput result;
    try {
      result = await processes.run(
        'lake',
        arguments,
        workingDirectory: project.root,
        timeout: timeout,
        stdin: stdin,
      );
    } on ProcessException catch (e) {
      throw DeputyException(
        ErrorCode.leanNotFound,
        '`lake` could not be started: ${e.message}.',
        hint:
            'Install Lean with elan, which reads the toolchain from '
            'proofs/lean-toolchain: `curl https://raw.githubusercontent.com/'
            'leanprover/elan/master/elan-init.sh -sSf | sh` (or `brew '
            'install elan-init`), then run deputy again.',
      );
    }
    if (result.timedOut) {
      throw DeputyException(
        ErrorCode.toolTimedOut,
        '`lake ${arguments.join(' ')}` did not finish within '
        '${timeout.inMinutes} minutes, so deputy stopped it.',
        hint:
            'Run it yourself in ${project.root} to see where it stalls (elan '
            'may be downloading $leanToolchain), then run deputy again.',
      );
    }
    return result;
  }

  DeputyException _failed(List<String> arguments, ProcessOutput result) =>
      DeputyException(
        ErrorCode.toolFailed,
        '`lake ${arguments.join(' ')}` failed with exit code '
        '${result.exitCode}: ${firstLines(result.stderr, result.stdout)}',
        hint:
            'Run it yourself in ${project.root} to see the whole output, fix '
            'what it reports, then run deputy again.',
      );
}

/// The first [count] non-empty lines of [text], or of [fallback] when [text]
/// is empty.
String firstLines(String text, String fallback, {int count = 5}) {
  final lines = [
    for (final line in (text.trim().isEmpty ? fallback : text).split('\n'))
      if (line.trim().isNotEmpty) line.trimRight(),
  ];
  if (lines.isEmpty) return '(no output)';
  return [
    ...lines.take(count),
    if (lines.length > count) '… (${lines.length - count} more lines)',
  ].join('\n');
}
