/// `deputy verify --proofs` (spec §7.8): checks every law in
/// `proofs/deputy.lock` against the code as it is now.
library;

import 'dart:io' show File;

import 'package:path/path.dart' as p;

import '../host.dart';
import '../package.dart';
import '../verify/tools.dart';
import 'attempt.dart';
import 'gate.dart';
import 'law.dart';
import 'lean.dart';
import 'parser.dart';
import 'project.dart';
import 'proofs_lock.dart';
import 'prover.dart' show provenWording;
import 'refinement.dart';
import 'translator.dart';

/// Where a proven law stands now (spec §7.8).
enum ProofCheckStatus {
  /// The gate passed, and the refinement too when a model function's Dart
  /// source changed: the law keeps its proven verdict.
  proven('proven'),

  /// The law, or its statement, changed since it was proven: tested or
  /// exhaustive until `deputy prove` proves it again.
  stale('stale'),

  /// The gate doesn't pass for it any more.
  gateFailed('gate-failed'),

  /// A model function's Dart source changed, and the model no longer
  /// matches it.
  mismatch('mismatch');

  const ProofCheckStatus(this.json);

  final String json;
}

/// One lock entry, checked.
final class ProofCheck {
  const ProofCheck({
    required this.entry,
    required this.status,
    this.reason,
    this.refined = false,
    this.gateProblems = const [],
    this.refinement,
    this.wording,
  });

  final ProofEntry entry;
  final ProofCheckStatus status;

  /// Why the law isn't proven now, for a person.
  final String? reason;

  /// Whether the refinement ran again, because the package's `lib/` or the
  /// Lean models changed.
  final bool refined;

  final List<GateProblem> gateProblems;

  /// What the refinement found, when it ran.
  final LawRefinement? refinement;

  /// The fixed proven wording (spec §4.3), when the law is proven.
  final String? wording;

  Map<String, Object?> toJson() => {
    'id': entry.id,
    'name': entry.name,
    'file': entry.file,
    'theorem': entry.theorem,
    'status': status.json,
    'reason': reason,
    'refined': refined,
    'gate': [for (final g in gateProblems) g.toJson()],
    'mismatches': [...?refinement?.mismatches.map((m) => m.toJson())],
    'refinementProblems': refinement?.problems ?? const <String>[],
    'wording': wording,
  };
}

/// What `deputy verify --proofs` found.
final class ProofsCheck {
  const ProofsCheck({required this.laws, this.lean});

  /// One check per lock entry, by id.
  final List<ProofCheck> laws;

  /// `lake --version`'s first line, or null when no law needed Lean.
  final String? lean;

  Map<String, Object?> toJson() => {
    'lean': lean,
    'laws': [for (final l in laws) l.toJson()],
  };
}

/// Checks the proofs lock of [package] (spec §7.8).
class ProofsChecker {
  ProofsChecker({
    required this.package,
    required this.processes,
    required this.tools,
    required this.log,
    required this.rerun,
    LeanTools? lean,
    Refinement? refinement,
  }) : project = ProofsProject(package.root),
       _lean = lean,
       _refinement = refinement;

  final DartPackage package;
  final ProcessRunner processes;
  final VerifyTools tools;
  final void Function(String line) log;

  /// The command that runs this again.
  final String rerun;

  final ProofsProject project;
  final LeanTools? _lean;
  final Refinement? _refinement;

  late final LeanTools lean =
      _lean ?? LeanTools(processes: processes, project: project);
  late final ProofPipeline pipeline = ProofPipeline(
    project: project,
    lean: lean,
    refinement:
        _refinement ??
        Refinement(
          processes: processes,
          package: package,
          project: project,
          log: log,
          rerun: rerun,
          tools: tools,
        ),
    log: log,
  );

  Future<ProofsCheck> check() async {
    final lock = ProofsLock.read(project.lockFile);
    if (lock.entries.isEmpty) return const ProofsCheck(laws: []);
    final entries = [...lock.entries.values]
      ..sort((a, b) => a.id.compareTo(b.id));

    final stale = <String, String>{};
    final current = await _currentLaws(entries, stale);
    final translation = translate([...current.values]);
    final statementHashes = {
      for (final t in translation.laws) t.law.id: t.statementHash,
    };
    for (final MapEntry(key: id, value: law) in [...current.entries]) {
      final entry = lock.entries[id]!;
      final clash = translation.rejected[law];
      if (law.lawHash != entry.lawHash) {
        stale[id] = 'The law changed since it was proven.';
      } else if (clash != null) {
        stale[id] = clash.message;
      } else if (statementHashes[id] != entry.statementHash) {
        stale[id] =
            'Its Lean statement changed since it was proven: this deputy '
            'translates it differently.';
      }
      if (stale.containsKey(id)) current.remove(id);
    }
    if (current.isEmpty) {
      return ProofsCheck(
        laws: [for (final entry in entries) _stale(entry, stale[entry.id])],
      );
    }

    // elan picks the toolchain from proofs/lean-toolchain, so the fixed
    // files come first. Everything deputy writes is put back afterwards:
    // checking changes nothing but the lock.
    final saved = project.snapshot();
    try {
      project.write(const {});
      final version = await lean.version();
      log(
        'deputy: checking the proofs of ${current.length} '
        '${current.length == 1 ? 'law' : 'laws'} with $version.',
      );
      final codeHash = treeHash(p.join(package.root, 'lib'));
      final modelsHash = project.modelsHash();
      final attempt = await pipeline.attempt(
        [...current.values],
        refine: (law) {
          final entry = lock.entries[law.id]!;
          return entry.codeHash != codeHash ||
              entry.modelsHash != modelsHash ||
              _modelsChanged(entry, law);
        },
      );
      _record(lock, attempt, codeHash: codeHash, modelsHash: modelsHash);
      return ProofsCheck(
        lean: version,
        laws: [
          for (final entry in entries)
            if (current[entry.id] case final law?)
              _result(entry, law, attempt)
            else
              _stale(entry, stale[entry.id]),
        ],
      );
    } finally {
      project.restore(saved);
    }
  }

  /// The laws of [entries] as they are now, by id. Records in [stale] why
  /// a law is missing.
  Future<Map<String, Law>> _currentLaws(
    List<ProofEntry> entries,
    Map<String, String> stale,
  ) async {
    final files = <String>{};
    for (final entry in entries) {
      final path = p.join(package.root, entry.file);
      if (File(path).existsSync()) {
        files.add(path);
      } else {
        stale[entry.id] = '${entry.file} is gone.';
      }
    }
    final parsed = files.isEmpty
        ? const <ParsedLaws>[]
        : await LawParser(package.root).parse([...files], tool: package.tool);
    final laws = {
      for (final r in parsed)
        for (final law in r.laws) law.id: law,
    };
    final current = <String, Law>{};
    for (final entry in entries) {
      if (stale.containsKey(entry.id)) continue;
      if (laws[entry.id] case final law?) {
        current[entry.id] = law;
      } else {
        // The id comes from the name: a renamed law, a removed one, and one
        // now outside the subset all land here.
        stale[entry.id] =
            'There is no law "${entry.name}" in ${entry.file} that deputy '
            'can prove: it was renamed or removed, or is outside the law '
            'subset now.';
      }
    }
    return current;
  }

  bool _modelsChanged(ProofEntry entry, Law law) =>
      law.models.length != entry.models.length ||
      !law.models.every((m) => entry.models.any((e) => e.matches(m)));

  /// Brings the lock entries of the laws the refinement passed again up to
  /// date with the code and models it checked.
  void _record(
    ProofsLock lock,
    ProofAttempt attempt, {
    required String codeHash,
    required String modelsHash,
  }) {
    var changed = false;
    for (final translated in attempt.translation.laws) {
      final law = translated.law;
      final refinement = attempt.refinementOf(law);
      if (refinement == null || !refinement.passed) continue;
      lock.prove(
        law,
        statementHash: translated.statementHash,
        codeHash: codeHash,
        modelsHash: modelsHash,
        evidence: refinement.evidence,
      );
      changed = true;
    }
    if (changed) lock.write(project.lockFile);
  }

  ProofCheck _stale(ProofEntry entry, String? reason) =>
      ProofCheck(entry: entry, status: ProofCheckStatus.stale, reason: reason);

  ProofCheck _result(ProofEntry entry, Law law, ProofAttempt attempt) {
    final refinement = attempt.refinementOf(law);
    if (!attempt.gated.contains(law)) {
      return ProofCheck(
        entry: entry,
        status: ProofCheckStatus.gateFailed,
        reason:
            'The gate doesn\'t pass for its proof now. Run `deputy prove '
            '${entry.file}` to prove it again.',
        gateProblems: attempt.failed[law] ?? const [],
      );
    }
    if (refinement != null && !refinement.passed) {
      return ProofCheck(
        entry: entry,
        status: ProofCheckStatus.mismatch,
        reason:
            'The Dart code or the Lean models changed since it was proven, '
            'and the Lean model no longer matches the Dart code. Fix the '
            'model in proofs/Models, then run `deputy prove ${entry.file}`.',
        refined: true,
        refinement: refinement,
      );
    }
    return ProofCheck(
      entry: entry,
      status: ProofCheckStatus.proven,
      refined: refinement != null,
      refinement: refinement,
      wording: provenWording(law, refinement?.evidence ?? entry.evidence),
    );
  }
}
