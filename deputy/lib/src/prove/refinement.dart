/// The refinement and translation checks (spec §7.6), and the replay of an
/// agent's counterexample (spec §7.7).
///
/// deputy writes sheriff properties that compare the Dart code with the
/// model server (`Server.lean`, spec §7.5), runs them with `dart test`, and
/// reads their `SHERIFF/1` records as `verify` does.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../deputy_files.dart';
import '../errors.dart';
import '../host.dart';
import '../package.dart';
import '../verify/record.dart';
import '../verify/test_events.dart';
import '../verify/tools.dart';
import 'law.dart';
import 'project.dart';

/// Where deputy writes the generated tests, relative to the package root.
const proveDirectory = '.dart_tool/deputy/prove';

/// How many cases each check runs (spec §7.6).
class RefinementSettings {
  const RefinementSettings({this.budget = 10000, this.runs = 1000});

  /// The exhaust phase's budget, `Exhaustive(budget: …)`.
  final int budget;

  /// The random cases, `Settings(runs: …)`.
  final int runs;
}

/// The two ways each check runs (spec §7.6).
enum CheckPhase {
  /// The exhaust phase, over each parameter's full range: integers at their
  /// representative values (spec §3.6).
  exhaustive,

  /// Random cases, from the law's own generators where they're portable.
  random,
}

/// What a generated property checks: a model function against its Dart
/// function, or a law's `Assume` and `Check` against the Dart law.
sealed class CheckTarget {
  const CheckTarget();

  /// The property's description for [phase]: how a record is matched back.
  String description(CheckPhase phase);
}

/// The refinement check of one model function.
final class ModelCheck extends CheckTarget {
  const ModelCheck(this.function);

  final ModelFunction function;

  @override
  String description(CheckPhase phase) =>
      'refinement (${phase.name}): ${function.lean}';
}

/// The translation check of one law.
final class TranslationCheck extends CheckTarget {
  const TranslationCheck(this.law);

  final Law law;

  @override
  String description(CheckPhase phase) =>
      'translation (${phase.name}): ${law.id}';
}

/// A case where the Dart code and Lean disagreed, shrunk by sheriff.
class Mismatch {
  const Mismatch({
    required this.property,
    required this.counterexample,
    required this.message,
    this.reproduce,
  });

  /// The generated property's description.
  final String property;

  /// The shrunk inputs, by label.
  final List<({String label, String value})> counterexample;

  /// What sheriff reported: which side answered what.
  final String message;

  /// The `sheriff1:` string that replays the case, or null.
  final String? reproduce;

  Map<String, Object?> toJson() => {
    'property': property,
    'counterexample': [
      for (final c in counterexample) {'label': c.label, 'value': c.value},
    ],
    'message': message,
    'reproduce': reproduce,
  };
}

/// How many cases backed a law (spec §7.6): the sum over its translation
/// check and the refinement of its model functions.
class RefinementEvidence {
  const RefinementEvidence({
    required this.exhaustiveCases,
    required this.exhaustComplete,
    required this.randomCases,
    required this.seeds,
  });

  /// The evidence [toJson] wrote, as `proofs/deputy.lock` keeps it.
  factory RefinementEvidence.fromJson(Map<String, Object?> json) {
    final exhaustive = (json['exhaustive']! as Map).cast<String, Object?>();
    final random = (json['random']! as Map).cast<String, Object?>();
    return RefinementEvidence(
      exhaustiveCases: exhaustive['cases']! as int,
      exhaustComplete: exhaustive['complete']! as bool,
      randomCases: random['cases']! as int,
      seeds: [for (final s in json['seeds']! as List) s as String],
    );
  }

  /// Cases the exhaust phase explored.
  final int exhaustiveCases;

  /// Whether every exhaust walk completed. When one didn't, sheriff ran
  /// random cases in its place, and they count in [randomCases].
  final bool exhaustComplete;

  /// Random cases that passed.
  final int randomCases;

  /// The seed of every run, in the order the properties ran.
  final List<String> seeds;

  Map<String, Object?> toJson() => {
    'exhaustive': {'cases': exhaustiveCases, 'complete': exhaustComplete},
    'random': {'cases': randomCases},
    'seeds': seeds,
  };
}

/// What the checks found for one law.
class LawRefinement {
  const LawRefinement({
    required this.law,
    required this.mismatches,
    required this.problems,
    required this.evidence,
  });

  final Law law;

  /// The cases where Dart and Lean disagreed: in the translation check or in
  /// one of its model functions' refinement.
  final List<Mismatch> mismatches;

  /// Why a check couldn't run or finish: a generated file that doesn't
  /// load, a health check, a property that never finished.
  final List<String> problems;

  final RefinementEvidence evidence;

  /// Whether every check of the law ran and passed.
  bool get passed => mismatches.isEmpty && problems.isEmpty;

  Map<String, Object?> toJson() => {
    'law': law.id,
    'passed': passed,
    'mismatches': [for (final m in mismatches) m.toJson()],
    'problems': problems,
    'evidence': evidence.toJson(),
  };
}

/// How a counterexample replay ended (spec §7.7).
enum ReplayStatus {
  /// The Dart law fails on the input: its `assume` lines pass, and its
  /// condition is false or throws.
  confirmed('confirmed'),

  /// The Dart law holds on the input, or its `assume` lines exclude it.
  notConfirmed('not-confirmed'),

  /// The proposal doesn't name a value of the right type for every
  /// parameter, so nothing ran.
  invalid('invalid');

  const ReplayStatus(this.json);

  final String json;
}

/// The Dart law's outcome on an agent's counterexample (spec §7.7).
class Replay {
  const Replay(this.status, this.message, {this.assume, this.check});

  final ReplayStatus status;

  /// What happened, for the report.
  final String message;

  /// The `assume` lines' outcome (`true`, `false` or `throws <type>`), or
  /// null when nothing ran.
  final String? assume;

  /// The condition's outcome, or null when the `assume` lines excluded the
  /// input or nothing ran.
  final String? check;

  bool get confirmed => status == ReplayStatus.confirmed;

  Map<String, Object?> toJson() => {
    'status': status.json,
    'message': message,
    'assume': assume,
    'check': check,
  };
}

/// Writes and runs the refinement and translation checks for a package.
///
/// [processes] and [log] go to the [VerifyTools] that runs the tests, unless
/// [tools] is given.
class Refinement {
  Refinement({
    required ProcessRunner processes,
    required this.package,
    required this.project,
    required void Function(String line) log,
    this.settings = const RefinementSettings(),
    this.rerun = 'deputy prove',
    VerifyTools? tools,
  }) : tools =
           tools ??
           VerifyTools(processes: processes, package: package, log: log);

  final DartPackage package;
  final ProofsProject project;
  final RefinementSettings settings;

  /// The command a hint tells the caller to run again.
  final String rerun;

  /// Runs `dart test` (or `flutter test`) and reads its events.
  final VerifyTools tools;

  /// Runs every check of [laws] against the model server, which
  /// `lake build server` must have built (spec §7.5).
  ///
  /// Throws `tool.failed` when the server isn't built, and the errors of
  /// [VerifyTools.test] when the test run itself fails.
  Future<List<LawRefinement>> run(List<Law> laws) async {
    if (laws.isEmpty) return const [];
    _requireServer();
    final suite = RefinementSuite(
      laws,
      packageName: package.name,
      settings: settings,
    );
    final files = _write(suite.files);
    final report = await tools.test(
      files,
      rerun: rerun,
      environment: {'SHERIFF_MODEL_SERVER': project.serverExecutable},
    );
    return [for (final law in laws) _lawResult(law, suite, report)];
  }

  /// Runs the Dart law [law] on [values], the agent's counterexample by
  /// parameter name, and says whether Dart confirms it (spec §7.7). The
  /// model server isn't involved.
  Future<Replay> replay(Law law, Map<String, String> values) async {
    final problem = replayProblem(law, values);
    if (problem != null) return Replay(ReplayStatus.invalid, problem);
    final files = _write({
      '$proveDirectory/$_clientFile': _client,
      replayFile: replaySource(law, values, packageName: package.name),
    });
    final report = await tools.test(files, rerun: rerun);
    final load = report.loadErrors.map((e) => e.message).join('\n');
    if (load.isNotEmpty) {
      return Replay(
        ReplayStatus.invalid,
        'The replay of ${law.id} did not load: $load',
      );
    }
    for (final test in report.tests) {
      for (final error in test.errors) {
        final outcome = _replayOutcome(error);
        if (outcome != null) return outcome;
      }
    }
    throw StateError(
      'The replay of ${law.id} reported no outcome: '
      '${report.tests.expand((t) => t.errors).join('\n')}',
    );
  }

  void _requireServer() {
    if (File(project.serverExecutable).existsSync()) return;
    throw DeputyException(
      ErrorCode.toolFailed,
      'The model server isn\'t built: there is no '
      '${p.relative(project.serverExecutable, from: package.root)}.',
      hint:
          'Build it with `lake build server` in ${project.root}, then run '
          '`$rerun` again.',
    );
  }

  /// Writes [files] (relative to the package root) after deleting the
  /// tests an earlier run left, and returns their paths.
  List<String> _write(Map<String, String> files) {
    final directory = Directory(p.join(package.root, proveDirectory));
    if (directory.existsSync()) {
      for (final entity in directory.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (entity is! Directory && _isGenerated(name)) entity.deleteSync();
      }
    }
    for (final MapEntry(key: path, value: content) in files.entries) {
      writeDeputyFile(package.root, path, content);
    }
    return [
      for (final path in files.keys)
        if (path.endsWith('_test.dart')) path,
    ];
  }

  LawRefinement _lawResult(Law law, RefinementSuite suite, TestRunReport run) {
    final targets = <CheckTarget>[
      TranslationCheck(law),
      for (final m in law.models) ModelCheck(m),
    ];
    final mismatches = <Mismatch>[];
    final problems = <String>[];
    var exhaustiveCases = 0;
    var exhaustComplete = true;
    var randomCases = 0;
    final seeds = <String>[];
    for (final target in targets) {
      final file = suite.fileOf(target);
      for (final error in run.loadErrors.where((e) => e.file == file)) {
        problems.add('${error.file} did not load: ${error.message}');
      }
      for (final phase in CheckPhase.values) {
        final description = target.description(phase);
        final outcome = run.tests
            .where((t) => t.name == description)
            .firstOrNull;
        if (outcome == null) {
          if (!run.loadErrors.any((e) => e.file == file)) {
            problems.add('"$description" did not run.');
          }
          continue;
        }
        final record = outcome.record;
        if (record?.seed case final String seed) seeds.add(seed);
        switch (outcome.status) {
          case TestStatus.passed:
            final explored = _explored(record);
            if (phase == CheckPhase.exhaustive && explored != null) {
              exhaustiveCases += explored.explored;
              if (!explored.complete) {
                exhaustComplete = false;
                randomCases += record?.cases ?? 0;
              }
            } else {
              if (phase == CheckPhase.exhaustive) exhaustComplete = false;
              randomCases += record?.cases ?? 0;
            }
          case TestStatus.failed when record?.failure != null:
            mismatches.add(_mismatch(description, record!.failure!));
          case TestStatus.healthCheck:
            problems.add(
              '"$description" failed its health check: '
              '${record?.healthCheck ?? outcome.errors.join('\n')}',
            );
          case _:
            problems.add(
              '"$description" ${outcome.status.json}: '
              '${outcome.errors.isEmpty ? 'no error' : outcome.errors.first}',
            );
        }
      }
    }
    return LawRefinement(
      law: law,
      mismatches: mismatches,
      problems: problems,
      evidence: RefinementEvidence(
        exhaustiveCases: exhaustiveCases,
        exhaustComplete: exhaustComplete,
        randomCases: randomCases,
        seeds: seeds,
      ),
    );
  }
}

/// `evidence.exhaustive` of [record]: how many cases the walk explored,
/// and whether it completed. Null when the run didn't exhaust.
({int explored, bool complete})? _explored(SheriffRecord? record) {
  if (record?.json['evidence'] case {
    'exhaustive': {'explored': final int explored, 'complete': final bool done},
  }) {
    return (explored: explored, complete: done);
  }
  return null;
}

Mismatch _mismatch(String property, SheriffFailure failure) => Mismatch(
  property: property,
  counterexample: failure.counterexample,
  message: failure.error ?? 'no message',
  reproduce: failure.reproduce,
);

/// What starts the error a replay test fails with, followed by its JSON.
const _replayMarker = 'DEPUTY-REPLAY ';

/// The file the replay writes, relative to the package root.
const replayFile = '$proveDirectory/replay_test.dart';

Replay? _replayOutcome(String error) {
  final start = error.indexOf(_replayMarker);
  if (start < 0) return null;
  final line = error.substring(start + _replayMarker.length).split('\n').first;
  final json = jsonDecode(line);
  if (json case {'assume': final String assume, 'check': final String? check}) {
    final confirmed = assume == 'true' && check != 'true';
    return Replay(
      confirmed ? ReplayStatus.confirmed : ReplayStatus.notConfirmed,
      switch ((assume, check)) {
        ('true', final String check) when check != 'true' =>
          'Dart confirms it: the assume lines hold, and the law is $check.',
        ('true', _) => 'Dart doesn\'t confirm it: the law holds there.',
        _ => 'Dart doesn\'t confirm it: the assume lines exclude it ($assume).',
      },
      assume: assume,
      check: check,
    );
  }
  return null;
}

bool _isGenerated(String name) =>
    name == _clientFile ||
    name == 'refinement_test.dart' ||
    name == 'replay_test.dart' ||
    RegExp(r'^translation_\d+_test\.dart$').hasMatch(name);

const _clientFile = 'model_server.dart';

/// The generated test files for a set of laws (spec §7.6), by path relative
/// to the package root.
///
/// - `model_server.dart`: the server's client and the outcome helpers;
/// - `refinement_test.dart`: the refinement check of every model function;
/// - `translation_<n>_test.dart`: the translation check of the laws of one
///   test file each, with that file's imports, so laws from different files
///   never share a namespace.
class RefinementSuite {
  RefinementSuite(
    this.laws, {
    required this.packageName,
    this.settings = const RefinementSettings(),
  }) {
    final byFile = <String, List<Law>>{};
    for (final law in laws) {
      (byFile[law.file] ??= []).add(law);
    }
    final testFiles = byFile.keys.toList()..sort();
    for (final (i, file) in testFiles.indexed) {
      _translations['$proveDirectory/translation_${i}_test.dart'] =
          byFile[file]!;
    }
    for (final law in laws) {
      for (final m in law.models) {
        if (!_models.any(m.sameAs)) _models.add(m);
      }
    }
  }

  final List<Law> laws;
  final String packageName;
  final RefinementSettings settings;

  final _models = <ModelFunction>[];
  final _translations = <String, List<Law>>{};

  static const refinementFile = '$proveDirectory/refinement_test.dart';

  /// The file that holds [target]'s properties.
  String fileOf(CheckTarget target) => switch (target) {
    ModelCheck() => refinementFile,
    TranslationCheck(:final law) =>
      _translations.entries.firstWhere((e) => e.value.contains(law)).key,
  };

  /// Every file, by path relative to the package root.
  Map<String, String> get files => {
    '$proveDirectory/$_clientFile': _client,
    refinementFile: _refinementTest(),
    for (final MapEntry(key: path, value: laws) in _translations.entries)
      path: _translationTest(laws),
  };

  String _refinementTest() {
    final libraries = _Libraries(packageName, [
      for (final m in _models) ...[
        m.library,
        for (final t in [...m.parameters, m.returns])
          if (t case EnumType(:final library)) library,
      ],
    ]);
    final out = _Writer()
      ..header(libraries, const [], from: proveDirectory)
      ..mainStart();
    for (final m in _models) {
      final names = [for (var i = 0; i < m.parameters.length; i++) 'a$i'];
      final dartCall =
          '${libraries.prefix(m.library)}.${m.name}(${names.join(', ')})';
      for (final phase in CheckPhase.values) {
        out.property(
          description: ModelCheck(m).description(phase),
          generators: [for (final t in m.parameters) _fullRange(t, libraries)],
          names: names,
          labels: null,
          phase: phase,
          settings: settings,
          body: [
            'final \$dart = \$ms.outcome(() => $dartCall);',
            'final \$lean = await \$server.call(',
            '  ${_literal(m.lean)},',
            '  [${names.map((n) => '\$ms.encode($n)').join(', ')}],',
            ');',
            '\$test.expect(',
            '  \$lean,',
            '  \$dart,',
            "  reason: 'The Lean model ${_escape(m.lean)} answers \${\$lean}, '",
            "      'and the Dart function ${_escape(m.name)} \${\$dart}.',",
            ');',
          ],
        );
      }
    }
    return (out..mainEnd()).toString();
  }

  String _translationTest(List<Law> laws) {
    final libraries = _Libraries(packageName, [
      for (final law in laws)
        for (final p in law.parameters)
          if (p.type case EnumType(:final library)) library,
    ]);
    final out = _Writer()
      ..header(libraries, laws.first.imports, from: laws.first.file)
      ..mainStart();
    for (final law in laws) {
      final names = [for (final p in law.parameters) p.name];
      final args = '[${names.map((n) => '\$ms.encode($n)').join(', ')}]';
      for (final phase in CheckPhase.values) {
        out.property(
          description: TranslationCheck(law).description(phase),
          generators: [
            for (final p in law.parameters)
              phase == CheckPhase.random && p.generatorPortable
                  ? p.generatorSource
                  : _fullRange(p.type, libraries),
          ],
          names: names,
          labels: names,
          phase: phase,
          settings: settings,
          body: [
            'final \$args = $args;',
            'final \$dartAssume = \$ms.outcome(() => ${_assumeSource(law)});',
            '\$test.expect(',
            '  await \$server.call(${_literal(law.assume)}, \$args),',
            '  \$dartAssume,',
            "  reason: 'The assume lines of the Dart law and "
                "${_escape(law.assume)} disagree.',",
            ');',
            "if (\$dartAssume != 'true') return;",
            'final \$dartCheck = \$ms.outcome(() {',
            for (final local in law.locals) '  ${local.source}',
            '  return (${law.result.source});',
            '});',
            '\$test.expect(',
            '  await \$server.call(${_literal(law.check)}, \$args),',
            '  \$dartCheck,',
            "  reason: 'The Dart law and ${_escape(law.check)} disagree.',",
            ');',
          ],
        );
      }
    }
    return (out..mainEnd()).toString();
  }
}

/// Why [values] can't be the counterexample of [law] (spec §7.7): a
/// parameter with no value, a value of the wrong type, or a name that isn't
/// a parameter. Null when they can.
String? replayProblem(Law law, Map<String, String> values) {
  for (final parameter in law.parameters) {
    final value = values[parameter.name];
    if (value == null) {
      return 'The counterexample has no value for ${parameter.name}.';
    }
    if (!_isValue(parameter.type, value)) {
      return '"$value" is not a ${parameter.type} value, for '
          '${parameter.name}.';
    }
  }
  final unknown = [
    for (final name in values.keys)
      if (!law.parameters.any((p) => p.name == name)) name,
  ];
  if (unknown.isEmpty) return null;
  return 'The counterexample names ${unknown.join(', ')}, which '
      '${unknown.length == 1 ? 'is not a parameter' : 'are not parameters'} '
      'of ${law.id}.';
}

bool _isValue(LawType type, String value) => switch (type) {
  IntType() => int.tryParse(value) != null,
  BoolType() => value == 'true' || value == 'false',
  EnumType(:final values) => values.contains(value),
};

/// The replay test of [law] on [values], which [replayProblem] accepts: it
/// runs the Dart law's `assume` lines and condition on them, from their
/// source, and fails with their outcomes after [_replayMarker].
String replaySource(
  Law law,
  Map<String, String> values, {
  required String packageName,
}) {
  assert(replayProblem(law, values) == null);
  final libraries = _Libraries(packageName, [
    for (final p in law.parameters)
      if (p.type case EnumType(:final library)) library,
  ]);
  final out = _Writer()
    ..header(libraries, law.imports, from: law.file, server: false)
    ..line('void main() {')
    ..line('  \$test.test(${_literal('replay: ${law.id}')}, () {');
  for (final p in law.parameters) {
    out.line(
      '    final ${p.name} = '
      '${_valueLiteral(p.type, values[p.name]!, libraries)};',
    );
  }
  out
    ..line('    final \$assume = \$ms.outcome(() => ${_assumeSource(law)});')
    ..line("    final \$check = \$assume == 'true'")
    ..line('        ? \$ms.outcome(() {');
  for (final local in law.locals) {
    out.line('            ${local.source}');
  }
  out
    ..line('            return (${law.result.source});')
    ..line('          })')
    ..line('        : null;')
    ..line(
      '    \$test.fail(${_literal(_replayMarker)} + '
      "\$convert.jsonEncode({'assume': \$assume, 'check': \$check}));",
    )
    ..line('  });')
    ..line('}');
  return out.toString();
}

/// [value], a value of [type], as a Dart literal.
String _valueLiteral(LawType type, String value, _Libraries libraries) =>
    switch (type) {
      IntType() => '${int.parse(value)}',
      BoolType() => value,
      EnumType(:final name, :final library) =>
        '${libraries.prefix(library)}.$name.$value',
    };

/// The Dart law's `assume` lines as one condition, from their source.
String _assumeSource(Law law) => law.assumptions.isEmpty
    ? 'true'
    : law.assumptions.map((a) => '(${a.source})').join(' && ');

/// A generator of every value of [type]. Integers are bounded to the whole
/// 64-bit range, so the exhaust phase runs them at their representative
/// values (spec §3.6); unbounded, they couldn't be exhausted.
String _fullRange(LawType type, _Libraries libraries) => switch (type) {
  IntType() =>
    '\$sheriff.integers(min: -9223372036854775808, '
        'max: 9223372036854775807)',
  BoolType() => '\$sheriff.booleans()',
  EnumType(:final name, :final library) =>
    '\$sheriff.enums(${libraries.prefix(library)}.$name.values)',
};

/// The package libraries a generated file imports, each with its own
/// prefix: `$m0`, `$m1`, … by path.
class _Libraries {
  _Libraries(this.packageName, Iterable<String> libraries)
    : paths = {...libraries}.toList()..sort();

  final String packageName;

  /// Paths relative to the package root, under `lib/`.
  final List<String> paths;

  String prefix(String library) => '\$m${paths.indexOf(library)}';

  Iterable<String> get imports sync* {
    for (final path in paths) {
      final uri = 'package:$packageName/${path.substring('lib/'.length)}';
      yield 'import ${_literal(uri)} as ${prefix(path)};';
    }
  }
}

/// Builds a generated test file line by line.
class _Writer {
  final _out = StringBuffer();

  void line([String text = '']) => _out.writeln(text);

  /// The file's header and imports: [lawImports] are a test file's, with
  /// relative URIs rewritten from [from] (a path relative to the package
  /// root) to [proveDirectory].
  void header(
    _Libraries libraries,
    List<LawImport> lawImports, {
    required String from,
    bool server = true,
  }) {
    line('// Generated by deputy prove (spec §7.6). Do not edit: deputy');
    line('// writes it again on every run.');
    line('// ignore_for_file: type=lint');
    line("@\$test.TestOn('vm')");
    line('library;');
    line();
    line("import 'dart:convert' as \$convert;");
    line();
    line("import 'package:sheriff/sheriff.dart' as \$sheriff;");
    line("import 'package:test/test.dart' as \$test;");
    line();
    line("import '$_clientFile' as \$ms;");
    libraries.imports.forEach(line);
    for (final import in lawImports) {
      line('import ${_literal(_rewrite(import.uri, from))}${import.rest};');
    }
    line();
    if (!server) return;
    line('late \$ms.ModelServer \$server;');
    line();
  }

  void mainStart() {
    line('void main() {');
    line(
      '  \$test.setUpAll(() async => \$server = await \$ms.ModelServer.start());',
    );
    line('  \$test.tearDownAll(() => \$server.close());');
  }

  void mainEnd() => line('}');

  /// One property of [generators], drawn into [names], running [body].
  void property({
    required String description,
    required List<String> generators,
    required List<String> names,
    required List<String>? labels,
    required CheckPhase phase,
    required RefinementSettings settings,
    required List<String> body,
  }) {
    final options = [
      if (phase == CheckPhase.exhaustive)
        'exhaustive: const \$sheriff.Exhaustive(budget: ${settings.budget}),'
      else
        'settings: const \$sheriff.Settings(runs: ${settings.runs}),',
      'timeout: const \$test.Timeout(Duration(minutes: 10)),',
    ];
    line();
    if (names.length <= 4) {
      line('  \$sheriff.forAll${names.length}(');
      line('    ${_literal(description)},');
      for (final g in generators) {
        line('    $g,');
      }
      line('    (${names.join(', ')}) async {');
      for (final b in body) {
        line('      $b');
      }
      line('    },');
      if (labels != null) {
        line('    labels: [${labels.map(_literal).join(', ')}],');
      }
    } else {
      line('  \$sheriff.property(');
      line('    ${_literal(description)},');
      line('    (\$t) async {');
      for (final (i, name) in names.indexed) {
        final label = labels == null ? 'arg${i + 1}' : labels[i];
        line(
          '      final $name = \$t.draw(${generators[i]}, '
          'label: ${_literal(label)});',
        );
      }
      for (final b in body) {
        line('      $b');
      }
      line('    },');
    }
    for (final o in options) {
      line('    $o');
    }
    line('  );');
  }

  @override
  String toString() => _out.toString();
}

/// [uri] as the generated file at [proveDirectory] imports it, when the test
/// file at [from] imports it as [uri]: a relative URI is resolved against
/// [from] and made relative to [proveDirectory] again.
String _rewrite(String uri, String from) {
  if (Uri.tryParse(uri)?.hasScheme ?? false) return uri;
  final target = p.posix.normalize(p.posix.join(p.posix.dirname(from), uri));
  return p.posix.relative(target, from: proveDirectory);
}

/// [text] as a single-quoted Dart string literal with no interpolation.
String _literal(String text) => "'${_escape(text)}'";

/// [text] escaped to go inside a single-quoted Dart string.
String _escape(String text) => text
    .replaceAll(r'\', r'\\')
    .replaceAll("'", r"\'")
    .replaceAll(r'$', r'\$')
    .replaceAll('\n', r'\n');

/// The client library every generated test imports: it starts the model
/// server named by `SHERIFF_MODEL_SERVER` and asks it one value at a time.
const _client = r'''
// Generated by deputy prove (spec §7.6). Do not edit: deputy writes it
// again on every run.
// ignore_for_file: type=lint
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The model server (spec §7.5): one process for the whole run.
class ModelServer {
  ModelServer._(this._process, this._answers, this._stderr);

  final Process _process;
  final StreamIterator<String> _answers;
  final StringBuffer _stderr;

  /// Starts the server `SHERIFF_MODEL_SERVER` names.
  static Future<ModelServer> start() async {
    final path = Platform.environment['SHERIFF_MODEL_SERVER'];
    if (path == null || path.isEmpty) {
      throw StateError(
        'SHERIFF_MODEL_SERVER is not set. deputy prove sets it to the model '
        'server it built (proofs/.lake/build/bin/server).',
      );
    }
    final process = await Process.start(path, const []);
    final stderr = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(stderr.write);
    final answers = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    return ModelServer._(process, answers, stderr);
  }

  /// The value [fn] returns for [args], each encoded as [encode] does.
  Future<String> call(String fn, List<String> args) async {
    _process.stdin.writeln(jsonEncode({'fn': fn, 'args': args}));
    await _process.stdin.flush();
    if (!await _answers.moveNext()) {
      throw StateError('The model server stopped: $_stderr');
    }
    final answer = jsonDecode(_answers.current);
    if (answer case {'ok': final String value}) return value;
    throw StateError(
      'The model server could not answer $fn(${args.join(', ')}): '
      '${answer is Map ? answer['error'] : answer}',
    );
  }

  Future<void> close() async {
    await _process.stdin.close();
    await _process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        _process.kill(ProcessSignal.sigkill);
        return _process.exitCode;
      },
    );
    await _answers.cancel();
  }
}

/// [value] as the server encodes it: an enum by its name, an `int` in
/// decimal, a `bool` as `true` or `false`.
String encode(Object? value) => value is Enum ? value.name : '$value';

/// What [body] returns, encoded, or `throws <type>` when it throws.
String outcome(Object? Function() body) {
  try {
    return encode(body());
  } catch (e) {
    return 'throws ${e.runtimeType}';
  }
}
''';
