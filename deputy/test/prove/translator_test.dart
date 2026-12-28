import 'dart:io';

import 'package:deputy/src/host.dart';
import 'package:deputy/src/prove/lean.dart';
import 'package:deputy/src/prove/project.dart';
import 'package:deputy/src/prove/translator.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'law_fixtures.dart';
import 'lean_support.dart';

/// Set to regenerate the goldens: `UPDATE_GOLDENS=1 dart test test/prove`.
final _update = Platform.environment['UPDATE_GOLDENS'] == '1';

void main() {
  group('translate', () {
    final translation = translate(goldenLaws());

    for (final file in [
      'Generated/Types.lean',
      'Generated/Statements.lean',
      'Generated/Theorems.lean',
    ]) {
      test('writes $file as the golden says', () {
        final golden = File(
          p.join('test', 'prove', 'goldens', p.basename(file)),
        );
        if (_update) golden.writeAsStringSync(translation.files[file]!);
        expect(translation.files[file], golden.readAsStringSync());
      });
    }

    test('translates every law, with a statement hash for each', () {
      expect(translation.rejected, isEmpty);
      expect(translation.laws.map((t) => t.law.id), [
        'discount_never_raises',
        'no_promo_keeps_the_price',
        'mod_stays_in_range',
        'double_negation',
        'by',
      ]);
      expect(translation.laws.first.statementHash, hasLength(64));
    });

    test('the statement hash changes with the law', () {
      final withBoth = translate([discountLaw()]).laws.single;
      final withOne = translate([
        discountLaw(assumeSubtotal: false),
      ]).laws.single;
      expect(withBoth.statementHash, isNot(withOne.statementHash));
    });

    test('leaves out a law whose id is taken, and says which', () {
      final second = discountLaw();
      final result = translate([discountLaw(), second]);
      expect(result.laws, hasLength(1));
      expect(result.rejected.keys.single, same(second));
      expect(
        result.rejected.values.single.message,
        contains('discount_never_raises'),
      );
    });
  });

  test(
    'the golden translation builds with models and proofs',
    () async {
      final package = Directory.systemTemp.createTempSync('deputy_c3_');
      addTearDown(() => package.deleteSync(recursive: true));
      final project = ProofsProject(package.path)
        ..write({...translate(goldenLaws()).files, ...modelsAndProofs});
      final build = await LeanTools(
        processes: const IoProcessRunner(),
        project: project,
      ).build();
      expect(build.exitCode, 0, reason: '${build.stdout}${build.stderr}');
    },
    tags: 'lean',
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
