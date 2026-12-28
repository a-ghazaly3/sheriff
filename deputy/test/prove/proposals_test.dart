import 'dart:io';

import 'package:deputy/src/errors.dart';
import 'package:deputy/src/prove/law_editor.dart';
import 'package:deputy/src/prove/proofs_lock.dart';
import 'package:deputy/src/prove/proposals.dart';
import 'package:deputy/src/prove/refinement.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'law_fixtures.dart';

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('deputy_proposals_'));
  tearDown(() => temp.deleteSync(recursive: true));

  group('readProposals', () {
    String write(String content) => (File(
      p.join(temp.path, 'proposals.json'),
    )..writeAsStringSync(content)).path;

    test('reads both kinds', () {
      final (:proposals, :problems) = readProposals(
        write('''
{"proposals": [
  {"law": "a", "kind": "assume", "condition": " x >= 0 ", "reason": "r"},
  {"law": "a", "kind": "counterexample", "values": {"x": "-1"},
   "reason": "r"}
]}'''),
      );
      expect(problems, isEmpty);
      expect((proposals.first as AssumptionProposal).line, 'assume(x >= 0);');
      expect((proposals.last as CounterexampleProposal).values, {'x': '-1'});
    });

    test('has none without a file', () {
      final result = readProposals(p.join(temp.path, 'none.json'));
      expect(result.proposals, isEmpty);
      expect(result.problems, isEmpty);
    });

    test('reports each entry it can\'t read, and keeps the rest', () {
      final (:proposals, :problems) = readProposals(
        write('''
{"proposals": [
  {"law": "a", "kind": "assume", "condition": "x); evil(", "reason": "r"},
  {"law": "a", "kind": "counterexample", "values": {"x": 1}, "reason": "r"},
  {"law": "a", "kind": "guess", "reason": "r"},
  {"law": "a", "kind": "assume", "condition": "x > 0", "reason": "r"}
]}'''),
      );
      expect(proposals, hasLength(1));
      expect(problems, [
        startsWith('Proposal 1: "condition" must be one Dart expression'),
        startsWith('Proposal 2: "values" must map'),
        startsWith('Proposal 3: "kind" must be'),
      ]);
    });

    test('reports a file that isn\'t JSON', () {
      expect(
        readProposals(write('{')).problems.single,
        startsWith('The proposals file isn\'t JSON'),
      );
    });
  });

  group('isOneExpression', () {
    test('accepts one expression', () {
      expect(isOneExpression('subtotal >= 0'), isTrue);
      expect(isOneExpression('a != b && f(a) < 3'), isTrue);
    });

    test('rejects more than one, or none', () {
      for (final text in ['', 'a); print(1', 'a; b', 'a\n&& b', 'a, b']) {
        expect(isOneExpression(text), isFalse, reason: text);
      }
    });
  });

  group('addAssumption', () {
    const block = '''
void main() {
  law1('a', integers(), (x) {
    assume(x != 1);
    final y = x;
    return y == x;
  });
}
''';

    test('adds the line after the last assume', () {
      expect(
        addAssumption(block, line: 2, condition: 'x >= 0'),
        contains('assume(x != 1);\nassume(x >= 0);\n    final y'),
      );
    });

    test('adds the line first in a body with no assume', () {
      final source = block.replaceFirst('    assume(x != 1);\n', '');
      expect(
        addAssumption(source, line: 2, condition: 'x >= 0'),
        contains('(x) {\nassume(x >= 0);\n    final y'),
      );
    });

    test('turns an expression body into a block', () {
      const source =
          "void main() {\n  law1('a', integers(), (x) => x == x);\n}\n";
      expect(
        addAssumption(source, line: 2, condition: 'x >= 0'),
        contains('(x) {\nassume(x >= 0);\nreturn x == x;\n});'),
      );
    });

    test('is null when no law is on the line', () {
      expect(addAssumption(block, line: 1, condition: 'x >= 0'), isNull);
    });
  });

  group('ProofsLock', () {
    const evidence = RefinementEvidence(
      exhaustiveCases: 56,
      exhaustComplete: true,
      randomCases: 2000,
      seeds: ['1a'],
    );

    test('writes and reads back its entries, sorted', () {
      final path = p.join(temp.path, 'deputy.lock');
      ProofsLock({})
        ..prove(
          discountLaw(),
          statementHash: 's',
          codeHash: 'c',
          modelsHash: 'm',
          evidence: evidence,
        )
        ..write(path);
      final text = File(path).readAsStringSync();
      expect(text, startsWith('{\n  "schema": "deputy.proofs/1",'));

      final entry = ProofsLock.read(path).entries['discount_never_raises']!;
      expect(entry.theorem, 'Theorems.discount_never_raises');
      expect(entry.statementHash, 's');
      expect(entry.toolchain, 'leanprover/lean4:v4.37.0');
      expect(entry.models.single.matches(applyDiscount), isTrue);
      expect(entry.evidence.randomCases, 2000);
      expect((entry.codeHash, entry.modelsHash), ('c', 'm'));
    });

    test('names a field an entry lacks', () {
      final path = p.join(temp.path, 'deputy.lock');
      File(path).writeAsStringSync(
        '{"schema": "deputy.proofs/1", "laws": {"x": {"file": "t.dart"}}}',
      );
      expect(
        () => ProofsLock.read(path),
        throwsA(
          isA<DeputyException>()
              .having((e) => e.code, 'code', ErrorCode.lockInvalid)
              .having((e) => e.message, 'message', contains('`name`')),
        ),
      );
    });

    test('is empty without a file, and lock.invalid when it isn\'t one', () {
      final path = p.join(temp.path, 'deputy.lock');
      expect(ProofsLock.read(path).entries, isEmpty);
      File(path).writeAsStringSync('{"schema": "deputy.lock/1"}');
      expect(
        () => ProofsLock.read(path),
        throwsA(
          isA<DeputyException>().having(
            (e) => e.code,
            'code',
            ErrorCode.lockInvalid,
          ),
        ),
      );
    });
  });
}
