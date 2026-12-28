@Tags(['lean'])
library;

import 'dart:io';

import 'package:deputy/src/host.dart';
import 'package:deputy/src/package.dart';
import 'package:deputy/src/prove/proofs_check.dart';
import 'package:deputy/src/prove/proofs_lock.dart';
import 'package:deputy/src/prove/prover.dart';
import 'package:deputy/src/verify/tools.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'lean_support.dart';
import 'shop_fixture.dart';

const _law = '''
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

const _id = 'discount_never_raises';

void main() {
  late Directory root;
  late DartPackage package;
  final logs = <String>[];

  String path(String relative) => p.join(root.path, relative);

  void write(String relative, String content) => File(path(relative))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);

  void edit(String relative, String from, String to) {
    final file = File(path(relative));
    final text = file.readAsStringSync();
    expect(text, contains(from));
    file.writeAsStringSync(text.replaceFirst(from, to));
  }

  ProofsLock lock() => ProofsLock.read(path('proofs/deputy.lock'));

  Future<ProofsCheck> check() => ProofsChecker(
    package: package,
    processes: const IoProcessRunner(),
    tools: VerifyTools(
      processes: const IoProcessRunner(),
      package: package,
      log: logs.add,
    ),
    log: logs.add,
    rerun: 'deputy verify --proofs',
  ).check();

  setUp(() async {
    root = Directory.systemTemp.createTempSync('deputy_proofs_check_');
    await createShop(root.path);
    write('test/laws_test.dart', _law);
    write('proofs/Models/Discount.lean', _model);
    write('proofs/Proofs/DiscountNeverRaises.lean', _proof);
    package = DartPackage.read(root.path);
    logs.clear();
    final outcome = await Prover(
      package: package,
      files: [path('test/laws_test.dart')],
      processes: const IoProcessRunner(),
      log: logs.add,
      rerun: 'deputy prove test/laws_test.dart',
    ).prove();
    expect(
      outcome.laws.single.status,
      LawProofStatus.proven,
      reason: '${outcome.laws.single.toJson()}',
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  test(
    'keeps a law proven, runs the refinement again when its model '
    'function changes, and finds a model that no longer matches',
    () async {
      // A draft proof nothing imports doesn't stop the gate, and checking
      // puts back the generated files it wrote.
      write('proofs/Proofs/Draft.lean', 'theorem d : 1 = 2 := by sorry\n');
      final theorems = File(path('proofs/Generated/Theorems.lean'));
      theorems.writeAsStringSync('${theorems.readAsStringSync()}-- mine\n');
      var result = (await check()).laws.single;
      expect(
        result.status,
        ProofCheckStatus.proven,
        reason: '${result.toJson()}',
      );
      expect(result.refined, isFalse);
      expect(result.wording, startsWith('proven for every input where'));
      expect(theorems.readAsStringSync(), endsWith('-- mine\n'));

      // A Lean model that is still proven but no longer matches the Dart
      // code: the refinement runs again and finds it.
      final model = File(path('proofs/Models/Discount.lean'));
      model.writeAsStringSync(_model.replaceFirst('subtotal - discount', '0'));
      result = (await check()).laws.single;
      expect(result.status, ProofCheckStatus.mismatch, reason: '$logs');
      expect(result.refined, isTrue);
      model.writeAsStringSync(_model);
      result = (await check()).laws.single;
      expect(result.status, ProofCheckStatus.proven);
      expect(
        result.refined,
        isFalse,
        reason: 'a mismatch left the lock alone, so the models match it again',
      );

      // The same behaviour, written differently.
      final before = lock().entries[_id]!.models.single.sourceHash;
      edit(
        'lib/discount.dart',
        'return subtotal - discount;',
        'return subtotal + -discount;',
      );
      result = (await check()).laws.single;
      expect(result.status, ProofCheckStatus.proven, reason: '$logs');
      expect(result.refined, isTrue);
      final after = lock().entries[_id]!.models.single.sourceHash;
      expect(after, isNot(before), reason: 'the lock follows the new code');
      expect((await check()).laws.single.refined, isFalse);

      // Different behaviour: the model no longer matches.
      edit('lib/discount.dart', 'discount <= 0', 'discount <= 1');
      result = (await check()).laws.single;
      expect(result.status, ProofCheckStatus.mismatch);
      expect(result.refinement!.mismatches, isNotEmpty);
      expect(result.wording, isNull);
      expect(
        lock().entries[_id]!.models.single.sourceHash,
        after,
        reason: 'a mismatch leaves the lock as it was',
      );
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 15)),
  );

  test(
    'finds a broken proof and a stale law, and needs no Lean without a '
    'law to check',
    () async {
      write(
        'proofs/Proofs/DiscountNeverRaises.lean',
        _proof.replaceFirst('split <;> grind', 'sorry'),
      );
      var check1 = await check();
      expect(check1.laws.single.status, ProofCheckStatus.gateFailed);
      expect(check1.laws.single.gateProblems, isNotEmpty);
      write('proofs/Proofs/DiscountNeverRaises.lean', _proof);

      edit('test/laws_test.dart', 'assume(subtotal >= 0);', '');
      check1 = await check();
      expect(check1.laws.single.status, ProofCheckStatus.stale);
      expect(check1.laws.single.reason, contains('law changed'));
      expect(check1.lean, isNull, reason: 'no law needed the gate');

      File(path('test/laws_test.dart')).deleteSync();
      check1 = await check();
      expect(check1.laws.single.status, ProofCheckStatus.stale);
      expect(check1.laws.single.reason, 'test/laws_test.dart is gone.');

      File(path('proofs/deputy.lock')).deleteSync();
      expect((await check()).laws, isEmpty);
    },
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
