/// The checker gate (spec §7.4): a proof counts only when every check passes.
///
/// The gate is plain code with no agent involved. It runs every check, so
/// one run shows every problem, and reports each as a [GateProblem].
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'law.dart';
import 'names.dart';
import 'lean.dart';
import 'project.dart';

/// The gate's checks, in the order they run (spec §7.4).
enum GateCheck {
  /// The fixed and generated files are unchanged, and nothing else is
  /// outside the agent's directories.
  files,

  /// No banned word in an agent's file.
  banned,

  /// `lake build` succeeds from an empty build directory.
  build,

  /// `leanchecker` replays every declaration through the kernel.
  kernel,

  /// Each theorem has its generated type, and uses no other axioms.
  theorems,
}

/// One thing the gate found wrong.
final class GateProblem {
  const GateProblem(this.check, this.message, {this.file, this.line});

  final GateCheck check;

  /// What's wrong, and what to do about it.
  final String message;

  /// The file, relative to `proofs/`, when the problem is in one.
  final String? file;

  /// The 1-based line in [file], when known.
  final int? line;

  @override
  String toString() =>
      '[${check.name}] ${file == null ? '' : '$file${line == null ? '' : ':$line'}: '}'
      '$message';

  Map<String, Object?> toJson() => {
    'check': check.name,
    'file': file,
    'line': line,
    'message': message,
  };
}

/// What the gate found.
final class GateResult {
  const GateResult(
    this.problems, {
    this.buildOutput = '',
    this.axioms = const {},
  });

  /// Empty when the gate passed.
  final List<GateProblem> problems;

  /// What `lake build` printed, for the agent to fix, or empty when the
  /// build didn't run.
  final String buildOutput;

  /// The axioms each generated theorem depends on, by theorem name.
  final Map<String, List<String>> axioms;

  bool get passed => problems.isEmpty;

  /// The problems with [law]'s own files and theorem, or the ones in no
  /// law's files (a build that fails anywhere fails every law).
  Iterable<GateProblem> about(Law law) => problems.where(
    (problem) =>
        mentions(problem.message, law.theorem) ||
        mentions(problem.message, law.proofTheorem) ||
        problem.file == null ||
        problem.file == moduleFileOf(law.proofModule) ||
        law.models.any((m) => problem.file == moduleFileOf(m.module)),
  );
}

/// Whether [text] names the Lean declaration [name] as a whole name, so
/// `Theorems.discount` isn't found in `Theorems.discount_twice`.
bool mentions(String text, String name) =>
    RegExp("(?<![\\w.'!?])${RegExp.escape(name)}(?![\\w.'!?])").hasMatch(text);

/// The module the gate builds: the theorems, and everything they import.
const theoremsModule = 'Generated.Theorems';

/// The file of a Lean module, relative to `proofs/`.
String moduleFileOf(String module) => '${module.replaceAll('.', '/')}.lean';

/// The modules the `import` lines of [source] name, outside comments.
Iterable<String> importsIn(String source) sync* {
  final line = RegExp(
    r'^[ \t]*(?:(?:public|meta|private)[ \t]+)*import[ \t]+(.*)$',
    multiLine: true,
  );
  for (final match in line.allMatches(stripComments(source))) {
    for (final name in match.group(1)!.trim().split(RegExp(r'\s+'))) {
      if (name.isNotEmpty && name != 'all') yield name;
    }
  }
}

/// Words no agent file may contain (spec §7.4), outside comments.
const bannedWords = {
  'sorry',
  'admit',
  'axiom',
  'unsafe',
  'implemented_by',
  'extern',
  'native_decide',
  'bv_decide',
  'run_cmd',
  'run_tac',
  'run_meta',
  'run_elab',
  'elab',
  'elab_rules',
  'macro',
  'macro_rules',
  'syntax',
  'declare_syntax_cat',
  'notation',
  'infix',
  'infixl',
  'infixr',
  'prefix',
  'postfix',
  'initialize',
  'builtin_initialize',
  'instance',
  'opaque',
  '#eval',
};

/// Module roots no agent file may import: Lean's and Lake's own, which give
/// metaprogramming, and the gate's checker.
const bannedImports = {'Lean', 'Lake', 'Gate'};

/// The checker gate for one `proofs/` project.
class Gate {
  Gate({required this.project, required this.lean});

  final ProofsProject project;
  final LeanTools lean;

  /// Runs every check on [laws], whose fixed and generated files must equal
  /// [expected] (paths relative to `proofs/`).
  ///
  /// The banned check reads only the agent files the build reaches
  /// ([reachable]): the build compiles nothing else, so a draft proof of a
  /// law not checked now can't fail the others.
  ///
  /// The build, kernel and theorem checks run only when the files and banned
  /// checks pass: until then the agent's files aren't worth building, and
  /// building them could run code the checks reject.
  Future<GateResult> run({
    required Map<String, String> expected,
    required List<Law> laws,
  }) async {
    final problems = [
      ...checkFiles(expected),
      ...checkBanned(reachable(expected)),
      ...checkWritten(laws),
    ];
    if (problems.isNotEmpty) return GateResult(problems);

    final buildDirectory = Directory(project.buildDirectory);
    if (buildDirectory.existsSync()) buildDirectory.deleteSync(recursive: true);
    final build = await lean.build(theoremsModule);
    final buildOutput = '${build.stdout}${build.stderr}';
    if (build.exitCode != 0) {
      return GateResult([
        ...buildErrors(buildOutput),
      ], buildOutput: buildOutput);
    }

    final kernel = await lean.leanchecker(_modulePrefixes());
    if (kernel.exitCode != 0) {
      problems.add(
        GateProblem(
          GateCheck.kernel,
          'leanchecker rejected a declaration when it replayed the build '
          'through the kernel: '
          '${firstLines(kernel.stderr, kernel.stdout)}. A declaration that '
          'got past `lake build` without the kernel checking it is not a '
          'proof.',
        ),
      );
    }
    final (theoremProblems, axioms) = await _checkTheorems(laws);
    problems.addAll(theoremProblems);
    return GateResult(problems, buildOutput: buildOutput, axioms: axioms);
  }

  /// The `files` check: [expected] is on disk as it is, and every other
  /// file is the agent's, the lake manifest or the lock.
  List<GateProblem> checkFiles(Map<String, String> expected) {
    final problems = <GateProblem>[];
    for (final MapEntry(key: path, value: content) in expected.entries) {
      final file = File(p.join(project.root, path));
      if (!file.existsSync()) {
        problems.add(
          GateProblem(
            GateCheck.files,
            'is missing. deputy writes it: run deputy prove again.',
            file: path,
          ),
        );
      } else if (file.readAsStringSync() != content) {
        problems.add(
          GateProblem(
            GateCheck.files,
            'differs from what deputy generated. Only deputy writes it; the '
            'agent may change only files under '
            '${agentDirectories.map((d) => '$d/').join(' and ')}.',
            file: path,
          ),
        );
      }
    }
    for (final path in _files()) {
      if (expected.containsKey(path) ||
          _allowedExtra.contains(path) ||
          agentDirectories.any((d) => path.startsWith('$d/'))) {
        continue;
      }
      problems.add(
        GateProblem(
          GateCheck.files,
          'is not a file deputy writes, and is outside '
          '${agentDirectories.map((d) => '$d/').join(' and ')}. Delete it.',
          file: path,
        ),
      );
    }
    return problems;
  }

  /// Part of the `files` check: the model and proof modules [laws] import
  /// are there. Without it, lake reports only that a file is missing, not
  /// which.
  List<GateProblem> checkWritten(List<Law> laws) {
    final problems = <GateProblem>[];
    final seen = <String>{};
    for (final law in laws) {
      for (final model in law.models) {
        final path = moduleFileOf(model.module);
        if (seen.add(path) && !File(p.join(project.root, path)).existsSync()) {
          problems.add(
            GateProblem(
              GateCheck.files,
              'is missing: write the Lean model of `${model.name}` here, as '
              '`def ${leanIdent(model.name)} : ${model.leanType}` in '
              '`namespace ${model.module}`.',
              file: path,
            ),
          );
        }
      }
      final path = moduleFileOf(law.proofModule);
      if (!File(p.join(project.root, path)).existsSync()) {
        problems.add(
          GateProblem(
            GateCheck.files,
            'is missing: write `theorem ${law.proofTheorem}` here, with the '
            'type `${law.statement}` applied to the models (see '
            'Generated/Theorems.lean).',
            file: path,
          ),
        );
      }
    }
    return problems;
  }

  /// The `banned` check over [files], agent files relative to `proofs/`.
  List<GateProblem> checkBanned(Iterable<String> files) => [
    for (final path in files)
      ...bannedIn(File(p.join(project.root, path)).readAsStringSync()).map(
        (b) => GateProblem(
          GateCheck.banned,
          '`${b.word}` is not allowed in the agent\'s files${_why(b.word)}.',
          file: path,
          line: b.line,
        ),
      ),
  ];

  /// The agent files the [expected] files import, directly or through each
  /// other: what `lake build` compiles. It reads every `import` line, so it
  /// may find more than Lean would, never less.
  List<String> reachable(Map<String, String> expected) {
    final found = <String>{};
    final queue = [for (final source in expected.values) ...importsIn(source)];
    while (queue.isNotEmpty) {
      final path = moduleFileOf(queue.removeLast());
      if (!agentDirectories.any((d) => path.startsWith('$d/'))) continue;
      final file = File(p.join(project.root, path));
      if (!file.existsSync() || !found.add(path)) continue;
      queue.addAll(importsIn(file.readAsStringSync()));
    }
    return found.toList()..sort();
  }

  /// Every file under `proofs/` outside `.lake/`, relative to `proofs/`.
  List<String> _files() => [
    for (final entity in Directory(
      project.root,
    ).listSync(recursive: true, followLinks: false))
      if (entity is! Directory)
        p.posix.joinAll(p.split(p.relative(entity.path, from: project.root))),
  ].where((path) => !path.startsWith('.lake/')).toList()..sort();

  /// The module prefixes `leanchecker` checks: those the build built.
  List<String> _modulePrefixes() => [
    for (final prefix in ['Sheriff', 'Generated', ...agentDirectories])
      if (Directory(
        p.join(project.buildDirectory, 'lib', 'lean', prefix),
      ).existsSync())
        prefix,
  ];

  Future<(List<GateProblem>, Map<String, List<String>>)> _checkTheorems(
    List<Law> laws,
  ) async {
    if (laws.isEmpty) {
      return (const <GateProblem>[], const <String, List<String>>{});
    }
    final input = [
      for (final law in laws)
        jsonEncode({
          'theorem': law.theorem,
          'statement': law.statement,
          'models': [for (final m in law.models) '${m.module}.${m.name}'],
        }),
    ].join('\n');
    final result = await lean.gateCheck('$input\n');
    if (result.exitCode != 0) {
      return (
        [
          GateProblem(
            GateCheck.theorems,
            'The gate\'s checker failed: '
            '${firstLines(result.stderr, result.stdout)}',
            file: 'Gate/Check.lean',
          ),
        ],
        const <String, List<String>>{},
      );
    }
    final problems = <GateProblem>[];
    final axioms = <String, List<String>>{};
    for (final line in const LineSplitter().convert(result.stdout)) {
      if (line.trim().isEmpty) continue;
      final json = jsonDecode(line) as Map<String, Object?>;
      final theorem = json['theorem'] as String;
      axioms[theorem] = [...(json['axioms'] as List).cast<String>()];
      for (final problem in (json['problems'] as List).cast<String>()) {
        problems.add(GateProblem(GateCheck.theorems, '$theorem: $problem.'));
      }
      final extra = (json['extraAxioms'] as List).cast<String>();
      if (extra.isNotEmpty) {
        problems.add(
          GateProblem(
            GateCheck.theorems,
            '$theorem depends on ${extra.map((a) => '`$a`').join(', ')}. '
            'Only propext, Classical.choice and Quot.sound are allowed: '
            'prove it without trusting compiled code or an added axiom.',
          ),
        );
      }
    }
    return (problems, axioms);
  }
}

/// Files under `proofs/` deputy allows besides its own and the agent's.
const _allowedExtra = {'lake-manifest.json', 'deputy.lock'};

String _why(String word) => switch (word) {
  'sorry' || 'admit' => ': finish the proof',
  'native_decide' ||
  'bv_decide' => ': they trust compiled code. Try `decide`, `grind` or `omega`',
  'instance' => ': the model server elaborates with the models in scope',
  _ => '',
};

/// The `build` check's problems: each `error:` line of [output] with its
/// file and line, or one problem with the output's start when it has none.
Iterable<GateProblem> buildErrors(String output) sync* {
  final pattern = RegExp(r'^error: (?:([^:\s][^:]*\.lean):(\d+):\d+: )?(.*)$');
  var found = false;
  for (final line in const LineSplitter().convert(output)) {
    final match = pattern.firstMatch(line.trim());
    if (match == null) continue;
    final message = match.group(3)!;
    // lake's summary lines repeat what the errors above them said.
    if (match.group(1) == null &&
        (message.startsWith('build failed') ||
            message.startsWith('Lean exited'))) {
      continue;
    }
    found = true;
    yield GateProblem(
      GateCheck.build,
      message,
      file: match.group(1),
      line: match.group(2) == null ? null : int.parse(match.group(2)!),
    );
  }
  if (!found) {
    yield GateProblem(
      GateCheck.build,
      '`lake build` failed: ${firstLines(output, '')}',
    );
  }
}

/// A banned word found in a file, at its 1-based [line].
typedef Banned = ({String word, int line});

/// The banned words, `set_option debug.`/`trace.` and banned imports in
/// [source], outside comments (spec §7.4).
///
/// Strings and character literals are skipped when looking for comments, so
/// `"--"` doesn't hide the rest of a line, but their contents are still
/// searched: a banned word in a string is reported too.
List<Banned> bannedIn(String source) {
  final code = stripComments(source);
  final found = <Banned>[];
  final lines = const LineSplitter().convert(code);
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    for (final match in _word.allMatches(line)) {
      final word = match.group(0)!;
      if (bannedWords.contains(word)) found.add((word: word, line: i + 1));
    }
    for (final match in _option.allMatches(line)) {
      found.add((word: 'set_option ${match.group(1)}.', line: i + 1));
    }
  }
  for (final match in _import.allMatches(code)) {
    for (final module in match.group(1)!.split(RegExp(r'\s+'))) {
      final root = module.replaceAll(RegExp('[«»]'), '').split('.').first;
      if (bannedImports.contains(root)) {
        final line = '\n'.allMatches(code.substring(0, match.start)).length + 1;
        found.add((word: 'import $module', line: line));
      }
    }
  }
  return found;
}

/// A word: letters, digits, `_`, `!`, `?` and `'`, optionally after `#`.
/// Dots split words, so a banned word inside a qualified name is found.
final _word = RegExp(r"#?[A-Za-z0-9_!?']+");

final _option = RegExp(r'\bset_option\s+(debug|trace)\.');

/// An `import` and the module names after it, up to the line's end.
final _import = RegExp(r'^\s*import\s+([^\n]*)$', multiLine: true);

/// [source] with each comment replaced by spaces (newlines kept, so line
/// numbers stay right): `--` to the end of the line, and `/- … -/`, which
/// nests. String and character literals are kept as they are.
String stripComments(String source) {
  final out = StringBuffer();
  var i = 0;
  var depth = 0;
  bool at(String text) => source.startsWith(text, i);
  void blank(int count) {
    for (var k = 0; k < count && i < source.length; k++, i++) {
      out.write(source[i] == '\n' ? '\n' : ' ');
    }
  }

  void keep(int count) {
    out.write(source.substring(i, i + count));
    i += count;
  }

  while (i < source.length) {
    if (depth > 0) {
      if (at('/-')) {
        depth++;
        blank(2);
      } else if (at('-/')) {
        depth--;
        blank(2);
      } else {
        blank(1);
      }
    } else if (at('/-')) {
      depth = 1;
      blank(2);
    } else if (at('--')) {
      while (i < source.length && source[i] != '\n') {
        blank(1);
      }
    } else if (at('"')) {
      keep(_stringLength(source, i));
    } else if (_charLiteral.matchAsPrefix(source, i) case final m?
        when i == 0 || !_identifierChar.hasMatch(source[i - 1])) {
      keep(m.end - i);
    } else {
      keep(1);
    }
  }
  return out.toString();
}

/// The length of the string literal starting at [start], up to and
/// including its closing quote, or to the end of [source].
int _stringLength(String source, int start) {
  var i = start + 1;
  while (i < source.length) {
    if (source[i] == r'\') {
      i += 2;
    } else if (source[i] == '"') {
      return i + 1 - start;
    } else {
      i++;
    }
  }
  return source.length - start;
}

final _charLiteral = RegExp(r"'(\\.[^']*|[^\\'])'");
final _identifierChar = RegExp(r"[A-Za-z0-9_'!?.»]");
