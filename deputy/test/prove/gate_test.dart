import 'dart:io';

import 'package:deputy/src/host.dart';
import 'package:deputy/src/prove/gate.dart';
import 'package:deputy/src/prove/lean.dart';
import 'package:deputy/src/prove/project.dart';
import 'package:deputy/src/prove/translator.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'law_fixtures.dart';
import 'lean_support.dart';

void main() {
  group('stripComments', () {
    test('blanks line and nested block comments, keeping lines', () {
      const source = 'a -- sorry\n/- x /- sorry -/\nsorry -/ b';
      final stripped = stripComments(source);
      expect(stripped, 'a         \n${' ' * 16}\n         b');
      expect(stripped.length, source.length);
    });

    test('doesn\'t read a comment start inside a string or a char', () {
      expect(stripComments('"--" sorry'), '"--" sorry');
      expect(stripComments(r'"\"--" sorry'), r'"\"--" sorry');
      expect(stripComments("'\"' sorry -- x"), "'\"' sorry     ");
      expect(stripComments("x' -- y"), "x'     ");
    });
  });

  group('bannedIn', () {
    for (final word in bannedWords) {
      test('finds $word', () {
        expect(bannedIn('theorem t : True := by\n  $word\n'), [
          (word: word, line: 2),
        ]);
      });
    }

    test('ignores comments and finds words in qualified names', () {
      expect(bannedIn('-- sorry\n/- axiom -/\nexact Foo.sorry'), [
        (word: 'sorry', line: 3),
      ]);
    });

    test('doesn\'t flag words that contain a banned one', () {
      expect(
        bannedIn('def sorryFree := 1\ndef instances := 2\n#check elabX'),
        isEmpty,
      );
    });

    test('finds debug and trace options, and allows others', () {
      expect(
        bannedIn(
          'set_option  debug.skipKernelTC true\n'
          'set_option trace.Meta true\n'
          'set_option maxHeartbeats 400000',
        ),
        [
          (word: 'set_option debug.', line: 1),
          (word: 'set_option trace.', line: 2),
        ],
      );
    });

    test('finds imports of Lean, Lake and the gate, and allows others', () {
      expect(
        bannedIn(
          'import Std\nimport Lean.Elab.Command\nimport Lake\n'
          'import Generated.Statements Gate.Check',
        ),
        [
          (word: 'import Lean.Elab.Command', line: 2),
          (word: 'import Lake', line: 3),
          (word: 'import Gate.Check', line: 4),
        ],
      );
    });
  });

  group('mentions', () {
    test('finds a whole name, not one inside a longer name', () {
      expect(
        mentions('Theorems.discount has type', 'Theorems.discount'),
        isTrue,
      );
      expect(mentions('(Theorems.discount)', 'Theorems.discount'), isTrue);
      expect(mentions('Theorems.discount_twice', 'Theorems.discount'), isFalse);
      expect(mentions('Theorems.discount.x', 'Theorems.discount'), isFalse);
      expect(mentions("Theorems.discount'", 'Theorems.discount'), isFalse);
      expect(mentions('MyTheorems.discount', 'Theorems.discount'), isFalse);
    });
  });

  group('importsIn', () {
    test('reads every import line, outside comments', () {
      expect(
        importsIn(
          '-- import Hidden\n'
          '/- import AlsoHidden -/\n'
          'import Generated.Statements Models.Discount\n'
          '  public import Proofs.Lemmas\n'
          'theorem t : True := trivial\n',
        ).toList(),
        ['Generated.Statements', 'Models.Discount', 'Proofs.Lemmas'],
      );
    });
  });

  group('the files check', () {
    late Directory package;
    late ProofsProject project;
    late Gate gate;
    late Map<String, String> expected;

    setUp(() {
      package = Directory.systemTemp.createTempSync('deputy_gate_');
      project = ProofsProject(package.path);
      gate = Gate(
        project: project,
        lean: LeanTools(processes: const IoProcessRunner(), project: project),
      );
      expected = {
        ...fixedFiles,
        ...translate([discountLaw()]).files,
      };
      project.write(expected);
    });
    tearDown(() => package.deleteSync(recursive: true));

    void write(String path, String content) => File(p.join(project.root, path))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);

    test('passes the files deputy wrote, the agent\'s, the manifest and the '
        'lock', () {
      write('Models/Discount.lean', '');
      write('lake-manifest.json', '{}');
      write('deputy.lock', '{}');
      expect(gate.checkFiles(expected), isEmpty);
    });

    test('fails an edited generated file', () {
      write(
        'Generated/Statements.lean',
        expected['Generated/Statements.lean']!.replaceAll('≤', '≥'),
      );
      expect(
        gate.checkFiles(expected).single,
        isA<GateProblem>()
            .having((g) => g.file, 'file', 'Generated/Statements.lean')
            .having((g) => g.message, 'message', contains('differs')),
      );
    });

    test('fails a missing fixed file, and a file outside the agent\'s '
        'directories', () {
      File(p.join(project.root, 'Sheriff', 'Prelude.lean')).deleteSync();
      write('Generated/Extra.lean', '');
      write('lakefile.lean', '');
      expect(gate.checkFiles(expected).map((g) => g.file), [
        'Sheriff/Prelude.lean',
        'Generated/Extra.lean',
        'lakefile.lean',
      ]);
    });

    test('reads for banned words only the agent files the build reaches', () {
      write('Models/Discount.lean', 'def applyDiscount := 0\n');
      write(
        'Proofs/DiscountNeverRaises.lean',
        'import Proofs.Lemmas\ntheorem x : True := trivial\n',
      );
      write('Proofs/Lemmas.lean', 'theorem l : True := by sorry\n');
      write('Proofs/Draft.lean', 'theorem d : True := by sorry\n');
      final reachable = gate.reachable(expected);
      expect(reachable, [
        'Models/Discount.lean',
        'Proofs/DiscountNeverRaises.lean',
        'Proofs/Lemmas.lean',
      ]);
      expect(gate.checkBanned(reachable).map((g) => (g.file, g.line)), [
        ('Proofs/Lemmas.lean', 1),
      ]);
    });

    test('names a missing model or proof module, once each', () {
      final law = discountLaw();
      expect(gate.checkWritten([law, law]).map((g) => g.file), [
        'Models/Discount.lean',
        'Proofs/DiscountNeverRaises.lean',
        'Proofs/DiscountNeverRaises.lean',
      ]);
      expect(
        gate.checkWritten([law]).first.message,
        contains(
          '`def applyDiscount : Int64 → Int64 → Int64` in '
          '`namespace Models.Discount`',
        ),
      );
      write('Models/Discount.lean', '');
      write('Proofs/DiscountNeverRaises.lean', '');
      expect(gate.checkWritten([law]), isEmpty);
    });
  });

  group('buildErrors', () {
    test('reads each error with its file and line, skipping the summary', () {
      final problems = buildErrors(
        '✖ [9/10] Building Proofs.T\n'
        'error: Proofs/T.lean:5:2: `grind` has failed\n'
        'error: Lean exited with code 1\n'
        'error: build failed\n',
      ).toList();
      expect(problems.single.file, 'Proofs/T.lean');
      expect(problems.single.line, 5);
      expect(problems.single.message, '`grind` has failed');
    });

    test('falls back to the output when no error line is found', () {
      expect(
        buildErrors('something odd\n').single.message,
        contains('something odd'),
      );
    });
  });

  group('with Lean', tags: 'lean', skip: leanSkip, () {
    late Directory package;
    late ProofsProject project;
    late LeanTools lean;
    late Gate gate;
    // The golden laws whose hand-written proofs are complete.
    final laws = goldenLaws()
        .where(
          (l) => const {
            'discount_never_raises',
            'no_promo_keeps_the_price',
            'double_negation',
          }.contains(l.id),
        )
        .toList();
    final expected = {...fixedFiles, ...translate(laws).files};

    setUp(() {
      package = Directory.systemTemp.createTempSync('deputy_gate_');
      project = ProofsProject(package.path);
      lean = LeanTools(processes: const IoProcessRunner(), project: project);
      gate = Gate(project: project, lean: lean);
      project.write({
        ...expected,
        for (final MapEntry(:key, :value) in modelsAndProofs.entries)
          if (!key.contains('ModStays') && !key.endsWith('By.lean')) key: value,
      });
    });
    tearDown(() => package.deleteSync(recursive: true));

    void write(String path, String content) =>
        File(p.join(project.root, path)).writeAsStringSync(content);

    test(
      'passes complete proofs, listing each theorem\'s axioms',
      () async {
        final result = await gate.run(expected: expected, laws: laws);
        expect(result.problems, isEmpty);
        expect(result.axioms.keys, [
          'Theorems.discount_never_raises',
          'Theorems.no_promo_keeps_the_price',
          'Theorems.double_negation',
        ]);
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );

    test('fails the skipKernelTC proof of 1 = 2, and leanchecker alone '
        'catches it', () async {
      write('Proofs/Evil.lean', _skipKernelTC);
      // A proof imports it, so the build would reach it.
      final proof = File(p.join(project.root, 'Proofs', 'DoubleNegation.lean'));
      proof.writeAsStringSync(
        'import Proofs.Evil\n${proof.readAsStringSync()}',
      );

      final result = await gate.run(expected: expected, laws: laws);
      expect(
        result.problems.map((g) => (g.check, g.line)),
        containsAll([
          (GateCheck.banned, 1),
          (GateCheck.banned, 3),
          (GateCheck.banned, 4),
        ]),
      );

      // Past the word list, the kernel check still rejects it.
      expect((await lean.build()).exitCode, 0);
      final kernel = await lean.leanchecker(['Proofs']);
      expect(kernel.exitCode, isNot(0));
      expect(
        '${kernel.stdout}${kernel.stderr}',
        contains('declaration type mismatch'),
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test(
      'fails a theorem that depends on another axiom',
      () async {
        write('Proofs/DoubleNegation.lean', '''
import Generated.Statements
theorem Proofs.double_negation : Statement.double_negation :=
  sorryAx _ false
''');
        final result = await gate.run(expected: expected, laws: laws);
        expect(result.problems.single.check, GateCheck.theorems);
        expect(result.problems.single.message, contains('`sorryAx`'));
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );

    test('fails a model that uses a partial def, which compiles to other '
        'code than it proves', () async {
      write('Models/Cart.lean', '''
import Generated.Types
namespace Models.Cart
partial def halve (price : Int64) : Int64 :=
  if price > 100 then halve (price - 100) else price / 2
def applyPromo (price : Int64) : Types.Promo → Int64
  | .none => price
  | .half => halve price
end Models.Cart
''');
      final result = await gate.run(expected: expected, laws: laws);
      expect(result.problems.single.check, GateCheck.theorems);
      expect(
        result.problems.single.message,
        allOf(contains('Models.Cart.halve'), contains('opaque')),
      );
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}

/// The 2026-12-17 spike's exploit: a false theorem the kernel never checked.
const _skipKernelTC = '''
import Lean
open Lean Elab Command
set_option debug.skipKernelTC true in
run_cmd liftCoreM <| addDecl <| .thmDecl {
  name := `Proofs.evil, levelParams := [],
  type := mkApp3 (mkConst ``Eq [1]) (mkConst ``Nat) (mkNatLit 1) (mkNatLit 2),
  value := mkApp2 (mkConst ``Eq.refl [1]) (mkConst ``Nat) (mkNatLit 1) }
''';
