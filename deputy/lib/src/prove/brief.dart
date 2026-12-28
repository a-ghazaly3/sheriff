/// The brief `deputy prove` gives the agent each round (spec §7.7, §7.9).
library;

import '../guard.dart';
import 'gate.dart';
import 'law.dart';
import 'lean.dart';
import 'names.dart';
import 'project.dart';
import 'refinement.dart';
import 'translator.dart';

/// What the last round left for the agent to fix.
final class ProveFeedback {
  const ProveFeedback({
    this.gate,
    this.mismatches = const [],
    this.proposals = const [],
  });

  /// The gate's result, or null before the gate first ran.
  final GateResult? gate;

  /// The refinement and translation mismatches, by law.
  final List<LawRefinement> mismatches;

  /// What happened to the agent's proposals, one line each.
  final List<String> proposals;
}

/// The brief for [round] of [rounds], about [laws].
String proveBrief({
  required List<TranslatedLaw> laws,
  required int round,
  required int rounds,
  required ProveFeedback feedback,
}) {
  final models = <String, ModelFunction>{
    for (final t in laws)
      for (final m in t.law.models) m.lean: m,
  };
  final out = StringBuffer()
    ..writeln(
      '# deputy prove: model these Dart functions in Lean and prove '
      'the laws',
    )
    ..writeln()
    ..writeln(
      'Round $round of $rounds. Work in `proofs/`, a Lean 4 project '
      'pinned to `$leanToolchain`, with no Mathlib. Build it with '
      '`$agentLake build Generated.Theorems` from the package root.',
    )
    ..writeln()
    ..writeln('## What you may change')
    ..writeln()
    ..writeln(
      'Only files under `proofs/Models/` and `proofs/Proofs/`, and '
      '`${GuardPolicy.proposalsFile}`. deputy undoes any other change and '
      'stops. Never edit the Dart code, the laws, or `proofs/Generated/`: '
      'the statements are generated from the laws, and a checker, not you, '
      'decides whether a proof counts.',
    )
    ..writeln()
    ..writeln('## Models')
    ..writeln()
    ..writeln(
      'Write one module per Dart library, a faithful translation of '
      'the Dart code, branch for branch. `int` is `Int64`, which wraps on '
      'overflow exactly like Dart on the VM; `~/` is `Sheriff.dartDiv` and '
      '`%` is `Sheriff.dartMod` (import `Sheriff.Prelude`); an enum is the '
      'generated `Types.<Name>` (import `Generated.Types`). deputy checks '
      'each model against the Dart function on thousands of inputs, so a '
      'model that differs from the code fails, however good its proof.',
    )
    ..writeln();
  for (final m in models.values) {
    out.writeln(
      '- `${m.lean} : ${m.leanType}` in `proofs/${moduleFile(m.module)}`, '
      'namespace `${m.module}`, modelling `${m.name}` in `${m.library}`.',
    );
  }
  if (models.isEmpty) out.writeln('- None: these laws call no functions.');
  out
    ..writeln()
    ..writeln('## Proofs')
    ..writeln();
  for (final t in laws) {
    final law = t.law;
    out
      ..writeln('### ${law.name} (`${law.file}:${law.line}`)')
      ..writeln()
      ..writeln(
        'Write `proofs/${moduleFile(law.proofModule)}`, importing '
        '`Generated.Statements` and the model modules, with:',
      )
      ..writeln()
      ..writeln('```lean')
      ..writeln(
        'theorem ${law.proofTheorem} : ${[law.statement, ...law.models.map((m) => m.lean)].join(' ')} := by',
      )
      ..writeln('```')
      ..writeln()
      ..writeln('The Dart law:')
      ..writeln()
      ..writeln('```dart');
    for (final a in law.assumptions) {
      out.writeln('assume(${a.source});');
    }
    for (final local in law.locals) {
      out.writeln(local.source);
    }
    out
      ..writeln('return ${law.result.source};')
      ..writeln('```')
      ..writeln()
      ..writeln('Its generated statement (never edit it):')
      ..writeln()
      ..writeln('```lean')
      ..write(t.text)
      ..writeln('```')
      ..writeln();
  }
  out
    ..writeln('## How to prove')
    ..writeln()
    ..writeln(
      '- Start with `intro`, then `simp [Assume.<id>, Check.<id>, '
      '<model>] at *`, then try `grind`. For `+` and `-` on `Int64`, '
      '`grind` usually closes the goal.',
    )
    ..writeln(
      '- Otherwise move to `Int` with `Int64.le_iff_toInt_le`, '
      '`Int64.lt_iff_toInt_lt`, `Int64.toInt_add`, `Int64.toInt_sub`, '
      '`Int64.toInt_mod`, `Int64.toInt_div`, `Int64.le_toInt` and '
      '`Int64.toInt_lt`, then `Int.bmod_eq_of_le` and `omega`.',
    )
    ..writeln(
      '- Not allowed (the gate rejects them): `sorry`, `admit`, '
      '`axiom`, `native_decide`, `bv_decide`, `unsafe`, `partial`/`opaque` '
      'in models, `implemented_by`, `extern`, `instance`, notations and '
      'macros, `#eval`, `set_option debug.`/`trace.`, and `import Lean`. '
      'A theorem may use only the axioms `propext`, `Classical.choice` and '
      '`Quot.sound`.',
    )
    ..writeln()
    ..writeln('## When a law can\'t be proven')
    ..writeln()
    ..writeln(
      'Never weaken a law or a statement. Write '
      '`${GuardPolicy.proposalsFile}` instead:',
    )
    ..writeln()
    ..writeln('```json')
    ..writeln('{"proposals": [')
    ..writeln(
      '  {"law": "<id>", "kind": "counterexample", "values": '
      '{"<param>": "<value>"}, "reason": "…"},',
    )
    ..writeln(
      '  {"law": "<id>", "kind": "assume", "condition": "<Dart '
      'condition>", "reason": "…"}',
    )
    ..writeln(']}')
    ..writeln('```')
    ..writeln()
    ..writeln(
      '- A **counterexample** is an input where the law is false: '
      'values as strings (ints in decimal, bools as true/false, enum values '
      'by name). deputy runs the Dart law on it; only a confirmed one '
      'counts.',
    )
    ..writeln(
      '- An **assumption** is a Dart condition over the law\'s '
      'parameters that rules out the inputs where it fails, such as '
      '`subtotal >= 0`. Only a person can approve it. Propose one only '
      'with a confirmed or proposed counterexample that it rules out.',
    );

  final problems = _problems(feedback);
  if (problems.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## What to fix from the last round')
      ..writeln()
      ..writeAll(problems.map((p) => '$p\n'));
  }
  return out.toString();
}

List<String> _problems(ProveFeedback feedback) {
  final lines = <String>[];
  final gate = feedback.gate;
  if (gate != null && !gate.passed) {
    for (final problem in gate.problems) {
      lines.add('- $problem');
    }
    if (gate.buildOutput.isNotEmpty) {
      lines
        ..add('')
        ..add('`lake build` said:')
        ..add('')
        ..add('```')
        ..add(firstLines(gate.buildOutput, '', count: 80))
        ..add('```');
    }
  }
  for (final refinement in feedback.mismatches) {
    for (final m in refinement.mismatches) {
      lines.add(
        '- ${m.property}: Lean and Dart disagree at '
        '${m.counterexample.map((c) => '${c.label} = ${c.value}').join(', ')}'
        ': ${m.message.trim()}. Fix the Lean model to match the Dart code.',
      );
    }
    for (final problem in refinement.problems) {
      lines.add('- ${refinement.law.id}: $problem');
    }
  }
  for (final proposal in feedback.proposals) {
    lines.add('- $proposal');
  }
  return lines;
}
