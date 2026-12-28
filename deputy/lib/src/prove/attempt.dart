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

  /// The translation of the laws the gate ran on.
  final Translation translation;

  /// The gate's last run.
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
  /// [refine] picks (all of them by default). The gate leaves out the proof
  /// modules in [ignored], of laws that aren't checked now.
  Future<ProofAttempt> attempt(
    List<Law> laws, {
    bool Function(Law law)? refine,
    Set<String> ignored = const {},
  }) async {
    var included = laws;
    var (translation, result) = await _gate(included, laws, ignored);
    final failed = <Law, List<GateProblem>>{};
    if (!result.passed) {
      final blamed = {
        for (final law in included)
          if (_blames(result, law)) law,
      };
      if (blamed.isNotEmpty && blamed.length < included.length) {
        for (final law in included) {
          failed[law] = result.about(law).toList();
        }
        included = [
          for (final law in included)
            if (!blamed.contains(law)) law,
        ];
        log(
          'deputy: the gate failed for ${_names(blamed)}; checking the '
          'other ${included.length} without them.',
        );
        (translation, result) = await _gate(included, laws, ignored);
      }
    }
    if (!result.passed) {
      for (final law in included) {
        failed[law] = result.about(law).toList();
      }
      return ProofAttempt(
        translation: translation,
        gate: result,
        failed: failed,
        gated: const {},
        refinements: const [],
      );
    }
    for (final law in included) {
      failed.remove(law);
    }
    final refined = [
      for (final law in included)
        if (refine?.call(law) ?? true) law,
    ];
    final refinements = refined.isEmpty
        ? const <LawRefinement>[]
        : await _refine(refined);
    return ProofAttempt(
      translation: translation,
      gate: result,
      failed: failed,
      gated: included.toSet(),
      refinements: refinements,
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

  /// Translates [included] (out of [all]), writes the project and runs the
  /// gate, leaving out the proofs of the other laws and [ignored].
  Future<(Translation, GateResult)> _gate(
    List<Law> included,
    List<Law> all,
    Set<String> ignored,
  ) async {
    final translation = translate(included);
    final expected = {
      ...fixedFiles,
      ...translation.files,
      'Server.lean': serverLean([for (final t in translation.laws) t.law]),
    };
    project.write(expected);
    final result = await gate.run(
      expected: expected,
      laws: [for (final t in translation.laws) t.law],
      ignored: {
        ...ignored,
        for (final law in all)
          if (!included.contains(law)) moduleFileOf(law.proofModule),
      },
    );
    return (translation, result);
  }

  /// Whether a problem of [result] is in [law]'s own proof: its proof file,
  /// or its theorem.
  bool _blames(GateResult result, Law law) => result.problems.any(
    (g) =>
        g.file == moduleFileOf(law.proofModule) ||
        g.message.contains(law.theorem) ||
        g.message.contains(law.proofTheorem),
  );
}

String _names(Iterable<Law> laws) => laws.map((l) => '"${l.name}"').join(', ');
