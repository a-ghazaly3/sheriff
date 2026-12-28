import 'dart:io';

import 'package:path/path.dart' as p;

import '../agents/agent.dart';
import '../agents/print.dart';
import '../config.dart';
import '../errors.dart';
import '../git.dart';
import '../output.dart';
import '../package.dart';
import '../prove/project.dart';
import '../prove/prover.dart';
import '../verify/tools.dart';
import 'deputy_command.dart';

/// `deputy prove`: proves the laws in test files with Lean, and checks that
/// the proven models match the Dart code (spec §7.7, design §8).
class ProveCommand extends DeputyCommand {
  ProveCommand(super.session) {
    argParser
      ..addOption(
        'agent',
        help:
            'The agent that writes the Lean models and proofs. Without it, '
            'prove checks the models and proofs already in proofs/.',
        allowed: [for (final agent in AgentName.values) agent.name],
      )
      ..addOption(
        'rounds',
        help:
            'How many times the gate\'s problems go back to the agent '
            '(default: `rounds` in deputy.yaml, 3).',
        valueHelp: 'n',
      );
  }

  @override
  String get name => 'prove';

  @override
  String get summary => 'Prove the laws in test files with Lean.';

  @override
  String get description =>
      'Prove the laws (law1–law4) in the given test files with Lean, and '
      'check that the proven models match the Dart code.\n\n'
      'deputy translates each law into a Lean statement; the agent writes '
      'models and proofs under proofs/; a gate checks them; and sheriff '
      'compares each model with the Dart code. Needs Lean (elan). Exits '
      'with 1 when a law isn\'t proven.';

  @override
  String get arguments => '<test file>...';

  @override
  List<String> get examples => [
    'deputy prove test/laws/discount_law_test.dart --agent claude',
    'deputy prove test/laws/discount_law_test.dart --json',
  ];

  @override
  Future<CommandResult> execute() async {
    final rest = argResults!.rest;
    if (rest.isEmpty) {
      throw usageError(
        '`deputy prove` takes the test files whose laws to prove: '
        '`deputy prove test/laws/discount_law_test.dart`.',
      );
    }
    final package = DartPackage.read(host.workingDirectory);
    final config = DeputyConfig.read(package.root) ?? const DeputyConfig();
    final rounds = roundsOption(config);
    final files = [for (final f in rest) _testFile(package, f)];
    final agentName = argResults!.option('agent');
    final agent = agentName == null
        ? null
        : agentAdapter(
            AgentName.byName(agentName)!,
            config: config,
            package: package,
            processes: host.processes,
            claudeTools: const [
              'Bash(lake -d proofs build:*)',
              'Bash(lake -d proofs env lean:*)',
            ],
          );
    final runsAgent = agent != null && agent is! PrintAdapter;
    final rerun = [
      'deputy prove',
      ...rest.map(shellQuote),
      if (agentName != null) '--agent $agentName',
      if (argResults!.option('rounds') case final String n) '--rounds $n',
    ].join(' ');
    final git = runsAgent
        ? await requireCleanWorkTree(
            host.processes,
            package.root,
            rerun: rerun,
            dirtyAllowed: const ['test', 'proofs'],
          )
        : null;
    if (runsAgent) VerifyTools.requireLockfile(package, rerun: rerun);

    final outcome = await Prover(
      package: package,
      files: files,
      processes: host.processes,
      log: output.log,
      rerun: rerun,
      agent: agent,
      git: git,
      rounds: rounds,
      ask: output.canPrompt ? _ask : null,
      interrupts: host.interrupts,
    ).prove();
    return ProveResult(package: package, outcome: outcome, rerun: rerun);
  }

  bool _ask(String question) {
    host.stdout.write('$question [y/N] ');
    final answer = host.readLine()?.trim().toLowerCase();
    return answer == 'y' || answer == 'yes';
  }

  /// The absolute path of [path], a test file in [package].
  String _testFile(DartPackage package, String path) {
    final absolute = p.normalize(p.join(package.root, path));
    if (!p.isWithin(package.root, absolute)) {
      throw DeputyException(
        ErrorCode.targetOutsidePackage,
        '$path is outside the package at ${package.root}.',
        hint: 'Run deputy prove in the package that holds the test file.',
      );
    }
    if (!absolute.endsWith('.dart')) {
      throw DeputyException(
        ErrorCode.targetNotDart,
        '$path isn\'t a Dart file.',
        hint:
            'Give the test file that declares the laws, e.g. '
            '`deputy prove test/laws/discount_law_test.dart`.',
      );
    }
    if (!File(absolute).existsSync()) {
      throw DeputyException(
        ErrorCode.targetNotFound,
        '$path doesn\'t exist.',
        hint: 'Check the path, relative to ${package.root}.',
      );
    }
    return absolute;
  }
}

/// The result of `deputy prove` (`deputy.prove/1`).
class ProveResult implements CommandResult {
  ProveResult({
    required this.package,
    required this.outcome,
    required this.rerun,
  });

  final DartPackage package;
  final ProveOutcome outcome;
  final String rerun;

  @override
  String get command => 'prove';

  @override
  int get exitCode => outcome.exitCode;

  @override
  Map<String, Object?> toJson() => {
    'package': {
      'name': package.name,
      'root': package.root,
      'flutter': package.isFlutter,
    },
    'toolchain': leanToolchain,
    'lean': outcome.lean,
    'agent': outcome.agent,
    'rounds': [for (final r in outcome.rounds) r.toJson()],
    'roundLimit': outcome.roundLimit,
    'costUsd': outcome.costUsd,
    'laws': [for (final l in outcome.laws) l.toJson()],
    'summary': {
      for (final status in LawProofStatus.values)
        status.json: outcome.laws.where((l) => l.status == status).length,
    },
    'next': outcome.exitCode == ExitCodes.ok ? null : rerun,
  };

  @override
  List<String> toLines(Style style) {
    final lines = <String>[];
    for (final law in outcome.laws) {
      final label = switch (law.status) {
        LawProofStatus.proven => style.green('proven'),
        LawProofStatus.unsupported => style.dim('unsupported'),
        LawProofStatus.assumptionProposed => style.yellow(
          'assumption proposed',
        ),
        _ => style.red(law.status.json),
      };
      lines.add('$label ${style.bold(law.name)} (${law.file}:${law.line})');
      if (law.wording case final wording?) lines.add('  $wording');
      for (final d in law.diagnostics) {
        lines.add('  line ${d.line}, column ${d.column}: ${d.message}');
      }
      for (final g in law.gateProblems.take(10)) {
        lines.add('  $g');
      }
      if (law.gateProblems.length > 10) {
        lines.add('  … ${law.gateProblems.length - 10} more gate problems');
      }
      for (final m in [...?law.refinement?.mismatches]) {
        lines.add(
          '  ${m.property}: '
          '${m.counterexample.map((c) => '${c.label} = ${c.value}').join(', ')}',
        );
        if (m.reproduce case final reproduce?) {
          lines.add('  Reproduce: $reproduce');
        }
      }
      for (final problem in [...?law.refinement?.problems]) {
        lines.add('  $problem');
      }
      for (final o in law.proposals) {
        lines.add('  ${o.message}');
      }
    }
    final proven = outcome.laws
        .where((l) => l.status == LawProofStatus.proven)
        .length;
    lines.add(
      '$proven of ${outcome.laws.length} '
      'law${outcome.laws.length == 1 ? '' : 's'} proven.',
    );
    if (outcome.costUsd case final num cost) {
      lines.add('Cost: \$${cost.toStringAsFixed(2)}');
    }
    if (outcome.exitCode != ExitCodes.ok) {
      lines.add(
        outcome.rounds.lastOrNull?.run?.ranAgent == false
            ? 'Next: give your agent the brief at '
                  '${outcome.rounds.last.brief}, then run `$rerun` again.'
            : 'Next: fix what is reported, then run `$rerun` again.',
      );
    }
    return lines;
  }
}
