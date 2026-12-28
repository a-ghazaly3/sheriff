/// One check of the laws' proofs, shared by `deputy prove` and
/// `deputy verify --proofs` (spec §7.7, §7.8): write the project, run the
/// gate, then the refinement and translation check.
library;

import '../errors.dart';
import 'gate.dart';
import 'law.dart';
import 'lean.dart';
import 'project.dart';
import 'refinement.dart';
import 'server.dart';
import 'translator.dart';

/// What one check of the proofs found.
final class ProofAttempt {
  const ProofAttempt({
    required this.translation,
    required this.gate,
    required this.failed,
    required this.gated,
    required this.refinements,
  });

  /// The translation of every law the translator accepted, also those the
  /// gate failed: the next brief is about all of them.
  final Translation translation;

  /// The laws the translator left out (an id or name clash), with why.
  Map<Law, Unsupported> get rejected => translation.rejected;

  /// What the gate found over its runs: the first run's problems with the
  /// laws it was run again without, then the last run's.
  final GateResult gate;

  /// The gate's problems for each law it failed.
  final Map<Law, List<GateProblem>> failed;

  /// The laws the gate passed.
  final Set<Law> gated;

  /// What the refinement found, for the laws it ran on.
  final List<LawRefinement> refinements;

  /// The refinement of [law], or null when it didn't run on it.
  LawRefinement? refinementOf(Law law) =>
      refinements.where((r) => r.law == law).firstOrNull;

  /// The laws the gate passed whose refinement, when it ran, passed too.
  Set<Law> get proven => {
    for (final law in gated)
      if (refinementOf(law)?.passed ?? true) law,
  };
}

/// Runs the gate and the refinement on laws (spec §7.4, §7.6).
class ProofPipeline {
  ProofPipeline({
    required this.project,
    required this.lean,
    required this.refinement,
    required this.log,
  }) : gate = Gate(project: project, lean: lean);

  final ProofsProject project;
  final LeanTools lean;
  final Refinement refinement;
  final Gate gate;
  final void Function(String line) log;

  /// Writes the project for [laws] and runs the gate. When it fails because
  /// of some laws' own files, it runs again without them, so the others can
  /// still pass. Then the refinement runs on the laws that passed and that
  /// [refine] picks (all of them by default).
  ///
  /// It leaves the project written for every law the translator accepted,
  /// so the agent sees each statement, also those the gate ran without.
  Future<ProofAttempt> attempt(
    List<Law> laws, {
    bool Function(Law law)? refine,
  }) async {
    final translation = translate(laws);
    var included = [for (final t in translation.laws) t.law];
    final first = await _gate(included);
    var result = first;
    final failed = <Law, List<GateProblem>>{};
    final blamed = {
      if (!first.passed)
        for (final law in included)
          if (_blames(first, law)) law,
    };
    if (blamed.isNotEmpty && blamed.length < included.length) {
      for (final law in blamed) {
        failed[law] = first.about(law).toList();
      }
      included = [
        for (final law in included)
          if (!blamed.contains(law)) law,
      ];
      log(
        'deputy: the gate failed for ${_names(blamed)}; checking the '
        'other ${included.length} without them.',
      );
      result = await _gate(included);
      // Back to every law, for the agent and for the next run.
      project.write(_expected(translation));
    }
    final gate = identical(result, first)
        ? first
        : GateResult(
            [for (final law in blamed) ...failed[law]!, ...result.problems],
            buildOutput: [
              first.buildOutput,
              result.buildOutput,
            ].where((o) => o.isNotEmpty).join('\n'),
            axioms: result.axioms,
          );
    if (!result.passed) {
      for (final law in included) {
        failed[law] = result.about(law).toList();
      }
      return ProofAttempt(
        translation: translation,
        gate: gate,
        failed: failed,
        gated: const {},
        refinements: const [],
      );
    }
    final refined = [
      for (final law in included)
        if (refine?.call(law) ?? true) law,
    ];
    return ProofAttempt(
      translation: translation,
      gate: gate,
      failed: failed,
      gated: included.toSet(),
      refinements: refined.isEmpty
          ? const <LawRefinement>[]
          : await _refine(refined),
    );
  }

  Future<List<LawRefinement>> _refine(List<Law> laws) async {
    final server = await lean.build('server');
    if (server.exitCode != 0) {
      throw DeputyException(
        ErrorCode.toolFailed,
        'The model server didn\'t build: '
        '${firstLines(server.stderr, server.stdout)}',
        hint:
            'Run `lake build server` in ${project.root} to see the whole '
            'output. Server.lean is generated: report this as a deputy bug.',
      );
    }
    return refinement.run(laws);
  }

  /// Writes the project for [laws] and runs the gate on them.
  Future<GateResult> _gate(List<Law> laws) async {
    final expected = _expected(translate(laws));
    project.write(expected);
    return gate.run(expected: expected, laws: laws);
  }

  /// The fixed and generated files for [translation].
  Map<String, String> _expected(Translation translation) => {
    ...fixedFiles,
    ...translation.files,
    'Server.lean': serverLean([for (final t in translation.laws) t.law]),
  };

  /// Whether a problem of [result] is in [law]'s own proof: its proof file,
  /// or its theorem.
  bool _blames(GateResult result, Law law) => result.problems.any(
    (g) =>
        g.file == moduleFileOf(law.proofModule) ||
        mentions(g.message, law.theorem) ||
        mentions(g.message, law.proofTheorem),
  );
}

String _names(Iterable<Law> laws) => laws.map((l) => '"${l.name}"').join(', ');
