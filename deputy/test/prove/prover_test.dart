@Tags(['lean'])
library;

import 'dart:io';

import 'package:deputy/src/agents/custom.dart';
import 'package:deputy/src/commands/prove.dart';
import 'package:deputy/src/git.dart';
import 'package:deputy/src/host.dart';
import 'package:deputy/src/package.dart';
import 'package:deputy/src/prove/proofs_lock.dart';
import 'package:deputy/src/prove/prover.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support.dart';
import 'lean_support.dart';
import 'shop_fixture.dart';

/// The discount law, with or without `assume(subtotal >= 0)`.
String _law({required bool nonNegative}) =>
    '''
import 'package:sheriff/sheriff.dart';
import 'package:shop/discount.dart';
import 'package:test/test.dart';

void main() {
  law2('discount never raises', integers(), integers(min: 0),
      (subtotal, discount) {
    assume(discount >= 0);
${nonNegative ? '    assume(subtotal >= 0);\n' : ''}    return applyDiscount(subtotal, discount) <= subtotal;
  });
}
''';

const _model = '''
namespace Models.Discount

def applyDiscount (subtotal discount : Int64) : Int64 :=
  if discount ≤ 0 then subtotal else subtotal - discount

end Models.Discount
''';

const _proof = '''
import Generated.Statements
import Models.Discount

theorem Proofs.discount_never_raises :
    Statement.discount_never_raises Models.Discount.applyDiscount := by
  intro subtotal discount h
  simp [Assume.discount_never_raises, Check.discount_never_raises,
    Models.Discount.applyDiscount] at *
  split <;> grind
''';

void main() {
  late Directory root;
  late DartPackage package;
  late String lawFile;
  final logs = <String>[];

  setUp(() async {
    root = Directory.systemTemp.createTempSync('deputy_prove_');
    await createShop(root.path);
    lawFile = p.join(root.path, 'test', 'laws_test.dart');
    File(lawFile).writeAsStringSync(_law(nonNegative: true));
    package = DartPackage.read(root.path);
    logs.clear();
  });
  tearDown(() => root.deleteSync(recursive: true));

  void write(String path, String content) => File(p.join(root.path, path))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);

  Prover prover({
    CustomAdapter? agent,
    GitWorkTree? git,
    Ask? ask,
    int rounds = 3,
  }) => Prover(
    package: package,
    files: [lawFile],
    processes: const IoProcessRunner(),
    log: logs.add,
    rerun: 'deputy prove test/laws_test.dart',
    agent: agent,
    git: git,
    rounds: rounds,
    ask: ask,
  );

  test(
    'proves a law whose model and proof are there, and locks it',
    () async {
      write('proofs/Models/Discount.lean', _model);
      write('proofs/Proofs/DiscountNeverRaises.lean', _proof);

      final outcome = await prover().prove();
      final law = outcome.laws.single;
      expect(law.status, LawProofStatus.proven, reason: '${law.toJson()}');
      expect(outcome.exitCode, 0);
      expect(
        law.wording,
        matches(
          RegExp(
            r'^proven for every input where `discount >= 0` and '
            r'`subtotal >= 0`, for a Lean model of `applyDiscount`\. The model '
            r'and the translation matched the Dart code on all [\d,]+ bounded '
            r'cases and [\d,]+ random cases \(VM\)\.$',
          ),
        ),
      );

      final lock = ProofsLock.read(p.join(root.path, 'proofs', 'deputy.lock'));
      final entry = lock.entries['discount_never_raises']!;
      expect(entry.file, 'test/laws_test.dart');
      expect(entry.theorem, 'Theorems.discount_never_raises');
      expect(entry.models.single.name, 'applyDiscount');
      expect(entry.platform, 'vm');

      final document = {
        'schema': 'deputy.prove/1',
        ...ProveResult(
          package: package,
          outcome: outcome,
          rerun: 'deputy prove test/laws_test.dart',
        ).toJson(),
      };
      expectMatchesSchema(document);
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test(
    'without a model or proof, the law is unproven and the gate says '
    'why',
    () async {
      final outcome = await prover().prove();
      final law = outcome.laws.single;
      expect(law.status, LawProofStatus.unproven);
      expect(law.gateProblems, isNotEmpty);
      expect(outcome.exitCode, 1);
      expect(
        File(
          p.join(root.path, 'proofs', 'Generated', 'Theorems.lean'),
        ).readAsStringSync(),
        contains('Proofs.discount_never_raises'),
      );
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test(
    'an agent writes the model and proof in a round, inside the guard',
    () async {
      write('agent/Discount.lean', _model);
      write('agent/Proof.lean', _proof);
      write(
        'agent/run.sh',
        'mkdir -p proofs/Models proofs/Proofs\n'
            'cp agent/Discount.lean proofs/Models/Discount.lean\n'
            'cp agent/Proof.lean proofs/Proofs/DiscountNeverRaises.lean\n',
      );
      final git = await _commitAll(root.path);

      final outcome = await prover(
        agent: CustomAdapter.fromConfig(
          const IoProcessRunner(),
          'sh agent/run.sh {brief}',
        ),
        git: git,
      ).prove();
      expect(outcome.laws.single.status, LawProofStatus.proven);
      expect(outcome.rounds, hasLength(1));
      expect(
        File(p.join(root.path, outcome.rounds.single.brief)).readAsStringSync(),
        allOf(
          contains('theorem Proofs.discount_never_raises'),
          contains('Models.Discount.applyDiscount'),
        ),
      );
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test(
    'a counterexample is confirmed against Dart, and an approved '
    'assumption is added to the law, which is then proven',
    () async {
      File(lawFile).writeAsStringSync(_law(nonNegative: false));
      write('proofs/Models/Discount.lean', _model);
      // The proof the law needs once it assumes subtotal >= 0.
      write('proofs/Proofs/DiscountNeverRaises.lean', _proof);
      write('agent/proposals.json', '''
{"proposals": [
  {"law": "discount_never_raises", "kind": "counterexample",
   "values": {"subtotal": "-9223372036854775808", "discount": "1"},
   "reason": "subtotal - discount wraps to the largest int."},
  {"law": "discount_never_raises", "kind": "assume",
   "condition": "subtotal >= 0",
   "reason": "the law fails only where subtotal - discount overflows."}
]}
''');
      write(
        'agent/run.sh',
        'mkdir -p .dart_tool/deputy/prove\n'
            'cp agent/proposals.json .dart_tool/deputy/prove/proposals.json\n',
      );
      final git = await _commitAll(root.path);
      final agent = CustomAdapter.fromConfig(
        const IoProcessRunner(),
        'sh agent/run.sh {brief}',
      );

      // Without a person to ask, the assumption waits.
      final waiting = await prover(agent: agent, git: git, rounds: 1).prove();
      final law = waiting.laws.single;
      expect(law.status, LawProofStatus.counterexample);
      expect(law.proposals.map((o) => o.status), ['confirmed', 'pending']);
      expect(
        File(lawFile).readAsStringSync(),
        isNot(contains('subtotal >= 0')),
      );

      // With one, it is added, and the law is proven.
      final questions = <String>[];
      final approved = await prover(
        agent: agent,
        git: git,
        rounds: 1,
        ask: (q) {
          questions.add(q);
          return true;
        },
      ).prove();
      expect(questions.single, contains('assume(subtotal >= 0);'));
      expect(
        File(lawFile).readAsStringSync(),
        contains('assume(subtotal >= 0);'),
      );
      expect(approved.laws.single.status, LawProofStatus.proven);
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 15)),
  );

  test(
    'approved assumptions for two laws in one file each go into their own '
    'law',
    () async {
      File(lawFile).writeAsStringSync('''
import 'package:sheriff/sheriff.dart';
import 'package:shop/discount.dart';
import 'package:test/test.dart';

void main() {
  law2('discount never raises', integers(), integers(min: 0),
      (subtotal, discount) {
    assume(discount >= 0);
    return applyDiscount(subtotal, discount) <= subtotal;
  });

  law2('a discount lowers the amount', integers(), integers(min: 0),
      (subtotal, discount) {
    assume(subtotal >= 0);
    return applyDiscount(subtotal, discount) < subtotal;
  });
}
''');
      write('.dart_tool/deputy/prove/proposals.json', '''
{"proposals": [
  {"law": "discount_never_raises", "kind": "assume",
   "condition": "subtotal >= 0", "reason": "overflow."},
  {"law": "a_discount_lowers_the_amount", "kind": "assume",
   "condition": "discount > 0", "reason": "no discount lowers nothing."}
]}
''');
      final outcome = await prover(ask: (_) => true).prove();
      expect(outcome.laws.expand((l) => l.proposals).map((o) => o.status), [
        'approved',
        'approved',
      ]);
      final text = File(lawFile).readAsStringSync();
      final first = text.indexOf("law2('discount never raises'");
      final second = text.indexOf("law2('a discount lowers the amount'");
      final subtotal = text.indexOf('assume(subtotal >= 0);');
      final discount = text.indexOf('assume(discount > 0);');
      expect(subtotal, inExclusiveRange(first, second));
      expect(discount, greaterThan(second));
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}

/// Makes [root] a git repository with everything committed, as the guard
/// needs, and opens it.
Future<GitWorkTree> _commitAll(String root) async {
  File(p.join(root, '.gitignore')).writeAsStringSync('.dart_tool/\n');
  for (final args in [
    ['init', '-q'],
    ['add', '-A'],
    [
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@example.com',
      'commit',
      '-q',
      '-m',
      'start',
    ],
  ]) {
    final result = await Process.run('git', args, workingDirectory: root);
    if (result.exitCode != 0) {
      throw StateError('git ${args.first}: ${result.stderr}');
    }
  }
  return GitWorkTree.open(const IoProcessRunner(), root);
}
