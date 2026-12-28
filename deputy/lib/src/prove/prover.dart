/// `deputy prove`'s pipeline (spec §7.7): parse, translate, gate, agent
/// rounds, proposals, refinement, and the proofs lock.
library;

import 'dart:io' show File, ProcessSignal;

import 'package:path/path.dart' as p;

import '../agents/agent.dart';
import '../agents/guarded_run.dart';
import '../agents/print.dart';
import '../deputy_files.dart';
import '../errors.dart';
import '../git.dart';
import '../guard.dart';
import '../host.dart';
import '../package.dart';
import '../verify/tools.dart';
import 'attempt.dart';
import 'brief.dart';
import 'gate.dart';
import 'law.dart';
import 'law_editor.dart';
import 'lean.dart';
import 'parser.dart';
import 'project.dart';
import 'proofs_lock.dart';
import 'proposals.dart';
import 'refinement.dart';
import 'translator.dart';

/// How proving one law ended (spec §7.7).
enum LawProofStatus {
  /// The gate passed and the model and translation matched the Dart code.
  proven('proven'),

  /// The gate didn't pass for it.
  unproven('unproven'),

  /// It's outside the law subset.
  unsupported('unsupported'),

  /// The gate passed, and Lean and Dart disagreed on an input.
  mismatch('mismatch'),

  /// The Dart law is false on an input the agent proposed: sheriff
  /// confirmed it.
  counterexample('counterexample'),

  /// The agent proposed an assumption that no person has approved yet.
  assumptionProposed('assumption-proposed');

  const LawProofStatus(this.json);

  final String json;
}

/// What happened to one proposal.
final class ProposalOutcome {
  const ProposalOutcome(this.proposal, this.status, this.message);

  final Proposal proposal;

  /// `confirmed`, `not-confirmed` or `invalid` for a counterexample;
  /// `approved`, `declined`, `pending` or `invalid` for an assumption.
  final String status;

  /// What it means, for the report and the next brief.
  final String message;

  Map<String, Object?> toJson() => {
    ...proposal.toJson(),
    'status': status,
    'message': message,
  };
}

/// One law's result.
final class LawProof {
  LawProof({
    required this.name,
    required this.file,
    required this.line,
    required this.status,
    this.law,
    this.diagnostics = const [],
    this.gateProblems = const [],
    this.refinement,
    this.proposals = const [],
    this.wording,
  });

  /// The law, or null when it's outside the subset.
  final Law? law;

  final String name;
  final String file;
  final int line;
  final LawProofStatus status;

  /// Why it's outside the subset.
  final List<Unsupported> diagnostics;

  /// The gate's problems with it.
  final List<GateProblem> gateProblems;

  /// What the refinement and translation check found, when they ran.
  final LawRefinement? refinement;

  final List<ProposalOutcome> proposals;

  /// The fixed proven wording (spec §4.3), for a proven law.
  final String? wording;

  Map<String, Object?> toJson() => {
    'id': law?.id,
    'name': name,
    'file': file,
    'line': line,
    'status': status.json,
    'theorem': law?.theorem,
    'diagnostics': [for (final d in diagnostics) d.toJson()],
    'gate': [for (final g in gateProblems) g.toJson()],
    'mismatches': [...?refinement?.mismatches.map((m) => m.toJson())],
    'refinementProblems': refinement?.problems ?? const <String>[],
    'evidence': refinement?.evidence.toJson(),
    'proposals': [for (final o in proposals) o.toJson()],
    'wording': wording,
  };
}

/// One agent round of `deputy prove`.
final class ProveRound {
  const ProveRound({
    required this.round,
    required this.brief,
    this.run,
    this.report,
  });

  /// 1 for the first round.
  final int round;

  /// The brief, relative to the package root.
  final String brief;

  /// The agent's run, or null when it couldn't start.
  final AgentRun? run;

  /// What the guard found, or null when no agent ran.
  final GuardReport? report;

  Map<String, Object?> toJson() => {
    'round': round,
    'brief': brief,
    'run': run?.toJson(),
    'guard': report?.toJson(),
  };
}

/// What `deputy prove` found.
final class ProveOutcome {
  const ProveOutcome({
    required this.laws,
    required this.rounds,
    required this.roundLimit,
    required this.lean,
    this.agent,
  });

  final List<LawProof> laws;
  final List<ProveRound> rounds;
  final int roundLimit;

  /// `lake --version`'s first line.
  final String lean;

  /// The agent's name, or null when none was set.
  final String? agent;

  /// 0 when every law is proven, 1 otherwise (spec §7.7).
  int get exitCode => laws.every((l) => l.status == LawProofStatus.proven)
      ? ExitCodes.ok
      : ExitCodes.testFailed;

  num? get costUsd {
    final costs = [for (final r in rounds) ?r.run?.costUsd];
    return costs.isEmpty ? null : costs.reduce((a, b) => a + b);
  }
}

/// Asks a person [question] and says whether they answered yes, or is null
/// when deputy can't prompt.
typedef Ask = bool Function(String question);

/// Runs `deputy prove` on [files] (spec §7.7).
class Prover {
  Prover({
    required this.package,
    required this.files,
    required this.processes,
    required this.log,
    required this.rerun,
    this.agent,
    this.git,
    this.rounds = 3,
    this.ask,
    this.interrupts = const Stream.empty(),
    LeanTools? lean,
    Refinement? refinement,
    VerifyTools? tools,
  }) : project = ProofsProject(package.root),
       _lean = lean,
       _refinement = refinement,
       _tools = tools;

  final DartPackage package;

  /// The test files, absolute.
  final List<String> files;

  final ProcessRunner processes;
  final void Function(String line) log;

  /// The command that runs this again.
  final String rerun;

  /// The agent, or null to check what's there without one.
  final AgentAdapter? agent;

  /// The work tree the guard restores from, when [agent] runs.
  final GitWorkTree? git;

  final int rounds;

  /// How to ask a person to approve an assumption, or null without a
  /// terminal.
  final Ask? ask;

  final Stream<ProcessSignal> interrupts;
  final ProofsProject project;

  final LeanTools? _lean;
  final Refinement? _refinement;
  final VerifyTools? _tools;

  late final LeanTools lean =
      _lean ?? LeanTools(processes: processes, project: project);
  late final VerifyTools tools =
      _tools ?? VerifyTools(processes: processes, package: package, log: log);
  late final Refinement refinement =
      _refinement ??
      Refinement(
        processes: processes,
        package: package,
        project: project,
        log: log,
        rerun: rerun,
        tools: tools,
      );
  late final ProofPipeline pipeline = ProofPipeline(
    project: project,
    lean: lean,
    refinement: refinement,
    log: log,
  );

  Future<ProveOutcome> prove() async {
    var parsed = await _parse();
    // elan picks the toolchain from proofs/lean-toolchain, so it comes first.
    project.write(const {});
    final version = await lean.version();
    final proveRounds = <ProveRound>[];
    final proposals = <String, List<ProposalOutcome>>{};
    var feedback = const ProveFeedback();
    late ProofAttempt attempt;
    for (var round = 1; ; round++) {
      final handled = await _handleProposals(parsed);
      for (final o in handled.outcomes) {
        (proposals[o.proposal.law] ??= []).add(o);
      }
      parsed = handled.parsed;
      attempt = await pipeline.attempt(parsed.laws);
      final done = attempt.proven.length == parsed.laws.length;
      final runsAgent = agent != null && round <= rounds;
      if (done || !runsAgent) break;
      feedback = ProveFeedback(
        gate: attempt.gate,
        mismatches: [
          for (final r in attempt.refinements)
            if (!r.passed) r,
        ],
        proposals: [
          ...handled.problems,
          for (final o in handled.outcomes) '${o.proposal.law}: ${o.message}',
        ],
      );
      final next = await _agentRound(
        round,
        attempt.translation,
        feedback,
        proveRounds,
      );
      if (!next) break;
    }
    _record(attempt);
    return ProveOutcome(
      laws: _results(parsed, attempt, proposals),
      rounds: proveRounds,
      roundLimit: rounds,
      lean: version,
      agent: agent?.name,
    );
  }

  Future<_Parsed> _parse() async {
    final results = await LawParser(
      package.root,
    ).parse(files, tool: package.tool);
    final laws = [for (final r in results) ...r.laws];
    final unsupported = [for (final r in results) ...r.unsupported];
    if (laws.isEmpty && unsupported.isEmpty) {
      final names = [for (final r in results) r.file].join(', ');
      throw DeputyException(
        ErrorCode.proveNoLaws,
        '$names declare${results.length == 1 ? 's' : ''} no law: deputy '
        'prove proves calls to law1–law4 from package:sheriff.',
        hint:
            'Write the property as a law (`law1(\'…\', integers(), (n) { '
            'assume(…); return …; })`), or give the test file that has one.',
      );
    }
    return _Parsed(laws, unsupported);
  }

  /// Runs agent round [round]. Returns whether to go on: false when the
  /// agent was handed off (`print`).
  Future<bool> _agentRound(
    int round,
    Translation translation,
    ProveFeedback feedback,
    List<ProveRound> rounds,
  ) async {
    final agent = this.agent!;
    final brief = '.dart_tool/deputy/prove/brief-$round.md';
    final briefPath = p.join(package.root, brief);
    writeDeputyFile(
      package.root,
      brief,
      proveBrief(
        laws: translation.laws,
        round: round,
        rounds: this.rounds,
        feedback: feedback,
      ),
    );
    if (agent is PrintAdapter) {
      rounds.add(
        ProveRound(
          round: round,
          brief: brief,
          run: await agent.run(briefPath: briefPath, packageRoot: package.root),
        ),
      );
      log(
        'deputy: wrote the prove brief: $brief. Give it to your agent, then '
        'run `$rerun` again.',
      );
      return false;
    }
    log(
      'deputy: round $round of ${this.rounds}: sending the laws to the '
      '${agent.name} agent. This can take several minutes.',
    );
    try {
      final (:run, :report) = await runGuarded(
        agent: agent,
        git: git!,
        policy: GuardPolicy.prove(),
        briefPath: briefPath,
        target: 'prove round $round',
        rerun: rerun,
        log: log,
        interrupts: interrupts,
      );
      rounds.add(
        ProveRound(round: round, brief: brief, run: run, report: report),
      );
    } on GuardedRunException catch (e) {
      rounds.add(
        ProveRound(round: round, brief: brief, run: e.run, report: e.report),
      );
      rethrow;
    }
    return true;
  }

  /// Reads the proposals file, if any, deletes it, and acts on each
  /// proposal (spec §7.7).
  Future<_Handled> _handleProposals(_Parsed parsed) async {
    final path = p.join(package.root, GuardPolicy.proposalsFile);
    final (:proposals, :problems) = readProposals(path);
    if (File(path).existsSync()) File(path).deleteSync();
    final outcomes = <ProposalOutcome>[];
    for (final proposal in proposals) {
      final law = parsed.laws.where((l) => l.id == proposal.law).firstOrNull;
      if (law == null) {
        outcomes.add(
          ProposalOutcome(
            proposal,
            'invalid',
            'There is no law with id ${proposal.law} in this run.',
          ),
        );
        continue;
      }
      final outcome = switch (proposal) {
        final CounterexampleProposal c => await _replay(law, c),
        final AssumptionProposal a => await _assume(law, a),
      };
      outcomes.add(outcome);
      // The edit moved the lines of the laws after it: read them again
      // before the next proposal finds its law by line.
      if (outcome.status == 'approved') parsed = await _parse();
    }
    return _Handled(outcomes, problems, parsed);
  }

  Future<ProposalOutcome> _replay(Law law, CounterexampleProposal c) async {
    final replay = await refinement.replay(law, c.values);
    final values = c.values.entries.map((e) => '${e.key} = ${e.value}');
    final message = switch (replay.status) {
      ReplayStatus.confirmed =>
        'sheriff confirmed the counterexample ${values.join(', ')} against '
            'the Dart law: it is false there. Fix the code, or add an '
            '`assume` that rules the input out.',
      ReplayStatus.notConfirmed =>
        'The Dart law holds at ${values.join(', ')}, or its assume lines '
            'exclude it, so this is no counterexample: ${replay.message}',
      ReplayStatus.invalid => replay.message,
    };
    return ProposalOutcome(c, replay.status.json, message);
  }

  Future<ProposalOutcome> _assume(Law law, AssumptionProposal a) async {
    final ask = this.ask;
    if (ask == null) {
      return ProposalOutcome(
        a,
        'pending',
        'Proposed for "${law.name}" (${law.file}:${law.line}): '
            '`${a.line}`, because ${a.reason} Only a person can add it: '
            'review it, add the line to the law yourself, or run '
            '`$rerun` in a terminal to approve it there.',
      );
    }
    final yes = ask(
      'The agent proposes adding `${a.line}` to the law "${law.name}" '
      '(${law.file}:${law.line}), because: ${a.reason}\n'
      'The law then claims nothing for the inputs it rules out; those need '
      'their own law if the code must handle them. Add it?',
    );
    if (!yes) {
      return ProposalOutcome(a, 'declined', 'A person declined `${a.line}`.');
    }
    final file = File(p.join(package.root, law.file));
    final before = file.readAsStringSync();
    final after = addAssumption(before, line: law.line, condition: a.condition);
    if (after == null) {
      return ProposalOutcome(
        a,
        'invalid',
        'deputy couldn\'t find the law at ${law.file}:${law.line} to edit.',
      );
    }
    file.writeAsStringSync(after);
    await tools.format([file.path]);
    log('deputy: added `${a.line}` to "${law.name}" in ${law.file}.');
    return ProposalOutcome(
      a,
      'approved',
      'A person approved `${a.line}`; deputy added it to the law.',
    );
  }

  /// Records the proven laws in the lock, and drops the entries of laws in
  /// these files that aren't proven now.
  void _record(ProofAttempt attempt) {
    final lock = ProofsLock.read(project.lockFile);
    final relative = {
      for (final f in files)
        p.posix.joinAll(p.split(p.relative(f, from: package.root))),
    };
    lock.entries.removeWhere((_, entry) => relative.contains(entry.file));
    final codeHash = treeHash(p.join(package.root, 'lib'));
    final modelsHash = project.modelsHash();
    for (final translated in attempt.translation.laws) {
      final law = translated.law;
      if (!attempt.proven.contains(law)) continue;
      lock.prove(
        law,
        statementHash: translated.statementHash,
        codeHash: codeHash,
        modelsHash: modelsHash,
        evidence: attempt.refinementOf(law)!.evidence,
      );
    }
    lock.write(project.lockFile);
  }

  List<LawProof> _results(
    _Parsed parsed,
    ProofAttempt attempt,
    Map<String, List<ProposalOutcome>> proposals,
  ) {
    final results = <LawProof>[];
    for (final law in parsed.laws) {
      if (attempt.rejected[law] case final problem?) {
        results.add(
          LawProof(
            law: law,
            name: law.name,
            file: law.file,
            line: law.line,
            status: LawProofStatus.unsupported,
            diagnostics: [problem],
          ),
        );
        continue;
      }
      final refinement = attempt.refinementOf(law);
      final outcomes = proposals[law.id] ?? const [];
      final status = attempt.proven.contains(law)
          ? LawProofStatus.proven
          : outcomes.any((o) => o.status == 'confirmed')
          ? LawProofStatus.counterexample
          : outcomes.any((o) => o.status == 'pending')
          ? LawProofStatus.assumptionProposed
          : refinement != null
          ? LawProofStatus.mismatch
          : LawProofStatus.unproven;
      results.add(
        LawProof(
          law: law,
          name: law.name,
          file: law.file,
          line: law.line,
          status: status,
          gateProblems: attempt.failed[law] ?? const [],
          refinement: refinement,
          proposals: outcomes,
          wording: status == LawProofStatus.proven
              ? provenWording(law, refinement!.evidence)
              : null,
        ),
      );
    }
    final byLaw = <(String, String?), List<Unsupported>>{};
    for (final d in parsed.unsupported) {
      (byLaw[(d.file, d.law)] ??= []).add(d);
    }
    for (final MapEntry(key: (file, name), value: diagnostics)
        in byLaw.entries) {
      results.add(
        LawProof(
          name: name ?? '(a group)',
          file: file,
          line: diagnostics.first.line,
          status: LawProofStatus.unsupported,
          diagnostics: diagnostics,
        ),
      );
    }
    return results;
  }
}

/// The fixed wording of the proven verdict for [law] (spec §4.3).
String provenWording(Law law, RefinementEvidence evidence) {
  final where = law.assumptions.isEmpty
      ? ''
      : ' where ${law.assumptions.map((a) => '`${a.source}`').join(' and ')}';
  final models = law.models.isEmpty
      ? ''
      : ', for a Lean model of '
            '${law.models.map((m) => '`${m.name}`').join(', ')}';
  final matched = law.models.isEmpty
      ? 'The translation matched'
      : 'The model and the translation matched';
  final bounded = evidence.exhaustComplete
      ? 'all ${_thousands(evidence.exhaustiveCases)} bounded cases'
      : '${_thousands(evidence.exhaustiveCases)} bounded cases';
  return 'proven for every input$where$models. $matched the Dart code on '
      '$bounded and ${_thousands(evidence.randomCases)} random cases (VM).';
}

String _thousands(int n) =>
    n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

final class _Parsed {
  const _Parsed(this.laws, this.unsupported);

  final List<Law> laws;
  final List<Unsupported> unsupported;
}

final class _Handled {
  const _Handled(this.outcomes, this.problems, this.parsed);

  final List<ProposalOutcome> outcomes;
  final List<String> problems;

  /// The laws after the approved edits.
  final _Parsed parsed;
}
