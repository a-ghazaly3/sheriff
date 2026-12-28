import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:deputy/src/errors.dart';
import 'package:deputy/src/host.dart';
import 'package:deputy/src/package.dart';
import 'package:deputy/src/prove/law.dart';
import 'package:deputy/src/prove/lean.dart';
import 'package:deputy/src/prove/project.dart';
import 'package:deputy/src/prove/refinement.dart';
import 'package:deputy/src/prove/server.dart';
import 'package:deputy/src/prove/translator.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'lean_support.dart';
import 'shop_fixture.dart';

void main() {
  group('RefinementSuite', () {
    final suite = RefinementSuite(
      [discountLaw(), goldLaw],
      packageName: 'shop',
      settings: const RefinementSettings(budget: 500, runs: 50),
    );
    final files = suite.files;

    test('writes the client, the refinement test and one translation test '
        'per law file', () {
      expect(files.keys, [
        '.dart_tool/deputy/prove/model_server.dart',
        '.dart_tool/deputy/prove/refinement_test.dart',
        '.dart_tool/deputy/prove/translation_0_test.dart',
      ]);
      expect(
        suite.fileOf(const TranslationCheck(goldLaw)),
        '.dart_tool/deputy/prove/translation_0_test.dart',
      );
      expect(
        suite.fileOf(const ModelCheck(price)),
        RefinementSuite.refinementFile,
      );
    });

    test('every file parses', () {
      for (final MapEntry(key: path, value: content) in files.entries) {
        final result = parseString(content: content, throwIfDiagnostics: false);
        expect(result.errors, isEmpty, reason: '$path:\n$content');
      }
    });

    test('runs on the VM only, with its own prefixes', () {
      final refinement = files[RefinementSuite.refinementFile]!;
      expect(refinement, contains("@\$test.TestOn('vm')"));
      expect(
        refinement,
        contains("import 'package:shop/discount.dart' as \$m0;"),
      );
      expect(
        refinement,
        contains("import 'package:shop/pricing.dart' as \$m1;"),
      );
    });

    test('checks each model function over its full range, exhaustively and '
        'at random', () {
      final refinement = files[RefinementSuite.refinementFile]!;
      expect(
        refinement,
        contains(
          "'refinement (exhaustive): Models.Discount.applyDiscount',\n"
          '    \$sheriff.integers(min: -9223372036854775808, '
          'max: 9223372036854775807),',
        ),
      );
      expect(
        refinement,
        contains(
          "'refinement (random): Models.Pricing.price',\n"
          '    \$sheriff.enums(\$m1.Tier.values),',
        ),
      );
      expect(
        refinement,
        contains(
          "final \$dart = \$ms.outcome(() => \$m0.applyDiscount(a0, a1));",
        ),
      );
      expect(
        refinement,
        contains('exhaustive: const \$sheriff.Exhaustive(budget: 500),'),
      );
      expect(
        refinement,
        contains('settings: const \$sheriff.Settings(runs: 50),'),
      );
    });

    test('checks each law with its own generators at random, and its '
        'source', () {
      final translation = files[suite.fileOf(TranslationCheck(goldLaw))]!;
      expect(translation, contains("import 'package:shop/pricing.dart';"));
      expect(
        translation,
        contains(
          "'translation (random): gold_never_costs_more',\n"
          '    enums(Tier.values),\n'
          '    integers(min: 0, max: 1000),\n'
          '    booleans(),\n',
        ),
      );
      expect(
        translation,
        contains(
          "'translation (exhaustive): gold_never_costs_more',\n"
          '    \$sheriff.enums(\$m0.Tier.values),\n',
        ),
      );
      expect(
        translation,
        contains(
          'final \$dartAssume = \$ms.outcome(() => '
          '(discount >= 0) && (subtotal >= 0));',
        ),
      );
      expect(
        translation,
        contains(
          '        final base = price(Tier.basic, amount, member);\n'
          '        return (price(tier, amount, member) <= base);',
        ),
      );
      expect(translation, contains("labels: ['tier', 'amount', 'member'],"));
    });

    test('draws a law parameter whose generator isn\'t portable over its '
        'full range', () {
      final law = discountLaw();
      final local = Law(
        id: law.id,
        name: law.name,
        file: law.file,
        line: law.line,
        parameters: const [
          LawParameter(
            name: 'discount',
            type: IntType(),
            generatorSource: 'discounts',
            generatorPortable: false,
          ),
          LawParameter(
            name: 'subtotal',
            type: IntType(),
            generatorSource: 'integers()',
            generatorPortable: true,
          ),
        ],
        assumptions: law.assumptions,
        locals: law.locals,
        result: law.result,
        models: law.models,
        lawHash: law.lawHash,
        imports: law.imports,
      );
      final translation = RefinementSuite([
        local,
      ], packageName: 'shop').files.values.last;
      expect(translation, isNot(contains('discounts')));
      expect(
        translation,
        contains(
          "'translation (random): discount_never_raises',\n"
          '    \$sheriff.integers(min: -9223372036854775808, '
          'max: 9223372036854775807),\n'
          '    integers(),\n',
        ),
      );
    });

    test('rewrites a relative import to the generated file\'s place', () {
      final law = discountLaw();
      final nested = Law(
        id: law.id,
        name: law.name,
        file: 'test/laws/discount_test.dart',
        line: law.line,
        parameters: law.parameters,
        assumptions: law.assumptions,
        locals: law.locals,
        result: law.result,
        models: law.models,
        lawHash: law.lawHash,
        imports: const [
          LawImport('../support/helpers.dart', ' as h'),
          LawImport('package:shop/discount.dart', ' show applyDiscount'),
        ],
      );
      final translation = RefinementSuite([
        nested,
      ], packageName: 'shop').files.values.last;
      expect(
        translation,
        contains("import '../../../test/support/helpers.dart' as h;"),
      );
      expect(
        translation,
        contains("import 'package:shop/discount.dart' show applyDiscount;"),
      );
    });
  });

  group('replayProblem', () {
    final law = discountLaw(nonNegative: false);

    test('accepts a value of the right type for each parameter', () {
      expect(
        replayProblem(law, {
          'subtotal': '-9223372036854775808',
          'discount': '1',
        }),
        isNull,
      );
    });

    test('names a missing value, a wrong one and an unknown name', () {
      expect(
        replayProblem(law, {'subtotal': '1'}),
        'The counterexample has no value for discount.',
      );
      expect(
        replayProblem(law, {'subtotal': 'x', 'discount': '1'}),
        '"x" is not a int value, for subtotal.',
      );
      expect(
        replayProblem(goldLaw, {
          'tier': 'platinum',
          'amount': '1',
          'member': 'true',
        }),
        '"platinum" is not a Tier value, for tier.',
      );
      expect(
        replayProblem(law, {'subtotal': '1', 'discount': '1', 'total': '0'}),
        'The counterexample names total, which is not a parameter of '
        'discount_never_raises.',
      );
    });

    test('its source parses', () {
      final source = replaySource(goldLaw, {
        'tier': 'gold',
        'amount': '3',
        'member': 'false',
      }, packageName: 'shop');
      expect(
        parseString(content: source, throwIfDiagnostics: false).errors,
        isEmpty,
        reason: source,
      );
      expect(source, contains(r'final tier = $m0.Tier.gold;'));
    });
  });

  test('run is tool.failed when the server isn\'t built', () async {
    final root = Directory.systemTemp.createTempSync('deputy_refinement_');
    addTearDown(() => root.deleteSync(recursive: true));
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: shop\n');
    final refinement = Refinement(
      processes: const IoProcessRunner(),
      package: DartPackage.read(root.path),
      project: ProofsProject(root.path),
      log: (_) {},
    );

    await expectLater(
      refinement.run([discountLaw()]),
      throwsA(
        isA<DeputyException>()
            .having((e) => e.code, 'code', ErrorCode.toolFailed)
            .having((e) => e.hint, 'hint', contains('lake build server')),
      ),
    );
    expect(await refinement.run(const []), isEmpty);
  });

  group(
    'against Lean',
    () {
      late Directory root;
      late Refinement refinement;
      late LeanTools lean;
      final logs = <String>[];

      setUpAll(() async {
        root = Directory.systemTemp.createTempSync('deputy_refinement_');
        await createShop(root.path);
        final project = ProofsProject(root.path)
          ..write({
            ...translate([discountLaw(), goldLaw]).files,
            ...goodModels,
            'Server.lean': serverLean([discountLaw(), goldLaw]),
          });
        lean = LeanTools(processes: const IoProcessRunner(), project: project);
        await _buildServer(lean);
        refinement = Refinement(
          processes: const IoProcessRunner(),
          package: DartPackage.read(root.path),
          project: project,
          log: logs.add,
          settings: const RefinementSettings(budget: 2000, runs: 200),
        );
      });
      tearDownAll(() => root.deleteSync(recursive: true));

      test(
        'a model that matches the Dart code passes, with evidence',
        () async {
          final results = await refinement.run([discountLaw(), goldLaw]);

          for (final result in results) {
            expect(result.passed, isTrue, reason: '${result.toJson()}');
            expect(result.evidence.exhaustComplete, isTrue);
            expect(result.evidence.exhaustiveCases, greaterThan(0));
            expect(result.evidence.randomCases, greaterThanOrEqualTo(400));
            expect(result.evidence.seeds, hasLength(4));
          }
          // tier × amount at its 7 representative values × member.
          expect(results[1].evidence.exhaustiveCases, 2 * 2 * 7 * 2);
        },
      );

      test('a planted mismatch is caught and shrunk', () async {
        File(
          p.join(root.path, 'proofs', 'Models', 'Discount.lean'),
        ).writeAsStringSync(plantedDiscountModel);
        await _buildServer(lean);

        final [discount] = await refinement.run([discountLaw()]);

        expect(discount.passed, isFalse);
        final model = discount.mismatches.firstWhere(
          (m) => m.property.startsWith('refinement'),
        );
        expect(model.counterexample, [
          (label: 'arg1', value: '0'),
          (label: 'arg2', value: '1'),
        ]);
        expect(model.message, contains('The Lean model'));
        expect(model.reproduce, startsWith('sheriff1:'));
        // The law still holds on the planted model, so only the refinement
        // check can catch it.
        expect(
          discount.mismatches.map((m) => m.property),
          everyElement(startsWith('refinement')),
        );
      });

      test('a counterexample is replayed against the Dart law', () async {
        final law = discountLaw(nonNegative: false);

        final confirmed = await refinement.replay(law, {
          'subtotal': '-9223372036854775808',
          'discount': '1',
        });
        expect(confirmed.status, ReplayStatus.confirmed);
        expect(confirmed.assume, 'true');
        expect(confirmed.check, 'false');

        final holds = await refinement.replay(law, {
          'subtotal': '5',
          'discount': '1',
        });
        expect(holds.status, ReplayStatus.notConfirmed);
        expect(holds.check, 'true');

        final excluded = await refinement.replay(discountLaw(), {
          'subtotal': '-9223372036854775808',
          'discount': '1',
        });
        expect(excluded.status, ReplayStatus.notConfirmed);
        expect(excluded.assume, 'false');
        expect(excluded.check, isNull);

        final invalid = await refinement.replay(law, {'subtotal': '1'});
        expect(invalid.status, ReplayStatus.invalid);
      });
    },
    tags: 'lean',
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}

Future<void> _buildServer(LeanTools lean) async {
  final build = await lean.build('server');
  if (build.exitCode != 0) {
    throw StateError(
      'lake build server failed:\n${build.stdout}${build.stderr}',
    );
  }
}
