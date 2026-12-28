@Tags(['lean'])
library;

import 'dart:io';

import 'package:deputy/src/host.dart';
import 'package:deputy/src/package.dart';
import 'package:deputy/src/prove/attempt.dart';
import 'package:deputy/src/prove/brief.dart';
import 'package:deputy/src/prove/lean.dart';
import 'package:deputy/src/prove/parser.dart';
import 'package:deputy/src/prove/project.dart';
import 'package:deputy/src/prove/refinement.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'lean_support.dart';
import 'shop_fixture.dart';

const _laws = '''
import 'package:sheriff/sheriff.dart';
import 'package:shop/discount.dart';
import 'package:test/test.dart';

void main() {
  law2('discount never raises', integers(), integers(min: 0),
      (subtotal, discount) {
    assume(discount >= 0);
    assume(subtotal >= 0);
    return applyDiscount(subtotal, discount) <= subtotal;
  });

  law1('no discount keeps the subtotal', integers(),
      (subtotal) => applyDiscount(subtotal, 0) == subtotal);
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

/// A proof that doesn't build: a number is no proof.
const _brokenProof = '''
import Generated.Statements
import Models.Discount

theorem Proofs.no_discount_keeps_the_subtotal :
    Statement.no_discount_keeps_the_subtotal Models.Discount.applyDiscount :=
  42
''';

void main() {
  late Directory root;
  final logs = <String>[];

  void write(String relative, String content) =>
      File(p.join(root.path, relative))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(content);

  setUp(() async {
    root = Directory.systemTemp.createTempSync('deputy_attempt_');
    await createShop(root.path);
    write('test/laws_test.dart', _laws);
    write('proofs/Models/Discount.lean', _model);
    write('proofs/Proofs/DiscountNeverRaises.lean', _proof);
    write('proofs/Proofs/NoDiscountKeepsTheSubtotal.lean', _brokenProof);
    logs.clear();
  });
  tearDown(() => root.deleteSync(recursive: true));

  test(
    'when one law\'s proof fails, proves the other, and keeps the failed '
    'one in the translation, the problems and the project',
    () async {
      final package = DartPackage.read(root.path);
      final parsed = await LawParser(package.root).parse([
        p.join(root.path, 'test', 'laws_test.dart'),
      ], tool: package.tool);
      final laws = parsed.single.laws;
      expect(laws, hasLength(2));
      final project = ProofsProject(root.path)..write(const {});
      final lean = LeanTools(
        processes: const IoProcessRunner(),
        project: project,
      );
      final pipeline = ProofPipeline(
        project: project,
        lean: lean,
        refinement: Refinement(
          processes: const IoProcessRunner(),
          package: package,
          project: project,
          log: logs.add,
          settings: const RefinementSettings(budget: 500, runs: 100),
        ),
        log: logs.add,
      );

      final attempt = await pipeline.attempt(laws);
      final [discount, noDiscount] = laws;
      expect(attempt.proven, {discount}, reason: '${attempt.gate.problems}');
      expect(attempt.failed.keys, [noDiscount]);
      expect(attempt.translation.laws.map((t) => t.law), laws);
      expect(
        attempt.gate.problems.map((g) => g.file),
        contains('Proofs/NoDiscountKeepsTheSubtotal.lean'),
      );
      expect(
        File(
          p.join(project.root, 'Generated', 'Theorems.lean'),
        ).readAsStringSync(),
        contains('Theorems.no_discount_keeps_the_subtotal'),
        reason: 'the project is written for both laws again',
      );

      final brief = proveBrief(
        laws: attempt.translation.laws,
        round: 1,
        rounds: 3,
        feedback: ProveFeedback(gate: attempt.gate),
      );
      expect(brief, contains('Statement.no_discount_keeps_the_subtotal'));
      expect(brief, contains('Proofs/NoDiscountKeepsTheSubtotal.lean'));
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
