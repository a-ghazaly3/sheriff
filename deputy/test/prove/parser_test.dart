import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:deputy/src/errors.dart';
import 'package:deputy/src/prove/law.dart';
import 'package:deputy/src/prove/parser.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The fixture package: a `lib/` with model functions and enums, and test
/// files with laws in and out of the subset.
final _fixture = Directory(p.join('test', 'fixtures', 'prove', 'laws'));

/// A copy of the fixture package in a temporary directory, with a package
/// config that resolves `package:laws` to it and everything else as the
/// workspace does, so the analyzer can resolve it without `pub get`.
Directory _fixturePackage() {
  final dir = Directory.systemTemp.createTempSync('deputy_prove_');
  for (final entity in _fixture.listSync(recursive: true)) {
    final relative = p.relative(entity.path, from: _fixture.path);
    if (entity is File) {
      entity.copySync(p.join(dir.path, relative));
    } else if (entity is Directory) {
      Directory(p.join(dir.path, relative)).createSync(recursive: true);
    }
  }
  final workspace = p.join(p.dirname(Directory.current.path), '.dart_tool');
  final config =
      jsonDecode(
            File(p.join(workspace, 'package_config.json')).readAsStringSync(),
          )
          as Map<String, Object?>;
  final packages = [
    for (final package
        in (config['packages']! as List).cast<Map<String, Object?>>())
      {
        ...package,
        'rootUri': _absolute(package['rootUri']! as String, workspace),
      },
    {
      'name': 'laws',
      'rootUri': '../',
      'packageUri': 'lib/',
      'languageVersion': '3.5',
    },
  ];
  File(p.join(dir.path, '.dart_tool', 'package_config.json'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(jsonEncode({'configVersion': 2, 'packages': packages}));
  return dir;
}

/// [rootUri] from a package config in [directory], made absolute.
String _absolute(String rootUri, String directory) {
  final uri = Uri.parse(rootUri);
  if (uri.hasScheme) return rootUri;
  return p.toUri(p.normalize(p.join(directory, uri.toFilePath()))).toString();
}

late Directory _package;
late ParsedLaws _supported;
late ParsedLaws _unsupported;

/// The law named [name] in the supported file.
Law _law(String name) => _supported.laws.singleWhere((l) => l.name == name);

/// The 1-based line in the fixture [file] after the line
/// `// unsupported: <key>`.
int _markedLine(String file, String key) {
  final lines = File(p.join(_fixture.path, 'test', file)).readAsLinesSync();
  final index = lines.indexWhere((l) => l.trim() == '// unsupported: $key');
  if (index < 0) throw StateError('No line marked $key in $file.');
  return index + 2;
}

/// The diagnostics of the law named [name] in the unsupported file.
List<Unsupported> _problems(String name) =>
    _unsupported.unsupported.where((u) => u.law == name).toList();

/// [expr] in a compact prefix form, to compare trees in one line.
String _show(LawExpr expr) => switch (expr) {
  IntLiteral(:final value) => '$value',
  BoolLiteral(:final value) => '$value',
  Reference(:final name) => name,
  EnumValue(:final type, :final value) => '${type.name}.$value',
  Binary(:final op, :final left, :final right) =>
    '(${_show(left)} ${op.dart} ${_show(right)})',
  Unary(:final op, :final operand) => '${op.dart}${_show(operand)}',
  Conditional(:final condition, :final then, :final otherwise) =>
    '(${_show(condition)} ? ${_show(then)} : ${_show(otherwise)})',
  Call(:final function, :final arguments) =>
    '${function.name}(${arguments.map(_show).join(', ')})',
};

void main() {
  setUpAll(() async {
    _package = _fixturePackage();
    final parsed = await LawParser(_package.path).parse([
      p.join(_package.path, 'test', 'supported_laws.dart'),
      p.join(_package.path, 'test', 'unsupported_laws.dart'),
    ]);
    _supported = parsed[0];
    _unsupported = parsed[1];
  });

  tearDownAll(() => _package.deleteSync(recursive: true));

  group('laws in the subset', () {
    test('every law in the file parses, in source order', () {
      expect(_supported.file, 'test/supported_laws.dart');
      expect(_supported.unsupported, isEmpty);
      expect(
        [for (final l in _supported.laws) l.name],
        [
          'applyDiscount a discount never raises the amount to pay',
          'applyDiscount nested group expression body',
          'every operator',
          'enums and model calls',
          'helper generator',
        ],
      );
    });

    test('full names come from the groups, and ids from the names', () {
      expect(
        [for (final l in _supported.laws) l.id],
        [
          'applydiscount_a_discount_never_raises_the_amount_to_pay',
          'applydiscount_nested_group_expression_body',
          'every_operator',
          'enums_and_model_calls',
          'helper_generator',
        ],
      );
    });

    test('a block body: assumptions, then the result', () {
      final law = _law(
        'applyDiscount a discount never raises the amount to pay',
      );
      expect(law.file, 'test/supported_laws.dart');
      expect(law.line, 14);
      expect(
        [for (final p in law.parameters) (p.name, '${p.type}')],
        [('subtotal', 'int'), ('discount', 'int')],
      );
      expect(
        [for (final a in law.assumptions) a.source],
        ['discount >= 0', 'subtotal >= 0'],
      );
      expect(
        [for (final a in law.assumptions) _show(a.value)],
        ['(discount >= 0)', '(subtotal >= 0)'],
      );
      expect(law.locals, isEmpty);
      expect(
        law.result.source,
        'applyDiscount(subtotal, discount) <= subtotal',
      );
      expect(
        _show(law.result.value),
        '(applyDiscount(subtotal, discount) <= subtotal)',
      );
    });

    test('an expression body has no assumptions or locals', () {
      final law = _law('applyDiscount nested group expression body');
      expect(law.assumptions, isEmpty);
      expect(law.locals, isEmpty);
      expect(law.parameters.single.type, const BoolType());
      expect(law.result.source, 'b || !b');
      expect(_show(law.result.value), '(b || !b)');
      expect(law.models, isEmpty);
    });

    test('every operator, literal and local', () {
      final law = _law('every operator');
      expect(
        [for (final l in law.locals) l.source],
        [
          'final sum = a + b - a * b;',
          'final int quotient = a ~/ b % 7;',
          'final negated = -a;',
          'final picked = c ? sum : quotient;',
        ],
      );
      expect(
        [for (final l in law.locals) '${l.name}: ${_show(l.expr)}'],
        [
          'sum: ((a + b) - (a * b))',
          'quotient: ((a ~/ b) % 7)',
          'negated: -a',
          'picked: (c ? sum : quotient)',
        ],
      );
      expect(
        [for (final l in law.locals) '${l.type}'],
        ['int', 'int', 'int', 'int'],
      );
      // && and || are left-associative: the tree is Dart's.
      expect(
        _show(law.result.value),
        '((((((sum < quotient) || (sum <= quotient)) || (sum > negated)) && '
        '((sum >= picked) == !c)) && (negated != -9223372036854775808)) && '
        '(picked == 16))',
      );
    });

    test(
      'enums, prefixed calls and model functions in order of first call',
      () {
        final law = _law('enums and model calls');
        final promo = law.parameters.first.type as EnumType;
        expect(promo.name, 'Promo');
        expect(promo.values, ['none', 'half', 'free']);
        expect(promo.library, 'lib/promo.dart');
        expect(promo.lean, 'Types.Promo');
        expect(
          _show(law.result.value),
          '(((promo == Promo.free) || (promo != promoFor(false))) || '
          '(off <= again))',
        );
        expect(
          _show(law.locals[1].expr),
          'twice(promoOff(promoFor(isEven(price)), price))',
        );
        expect(
          [for (final m in law.models) (m.name, m.library)],
          [
            ('promoOff', 'lib/promo.dart'),
            ('twice', 'lib/src/cart_math.dart'),
            ('promoFor', 'lib/promo.dart'),
            ('isEven', 'lib/src/cart_math.dart'),
          ],
        );
        final promoOff = law.models.first;
        expect(promoOff.parameters, [promo, const IntType()]);
        expect(promoOff.returns, const IntType());
        expect(promoOff.lean, 'Models.Promo.promoOff');
        expect(promoOff.leanType, 'Types.Promo → Int64 → Int64');
        expect(law.models[1].lean, 'Models.Src.CartMath.twice');
        expect(law.models[2].returns, promo);
        expect(law.models[3].returns, const BoolType());
        expect(law.enums.toSet(), {promo});
      },
    );

    test('a model function hashes its declaration without its doc comment', () {
      final discount = _law(
        'applyDiscount a discount never raises the amount to pay',
      ).models.single;
      const declaration =
          'int applyDiscount(int subtotal, int discount) {\n'
          '  if (discount <= 0) return subtotal;\n'
          '  return subtotal - discount;\n'
          '}';
      expect(
        discount.sourceHash,
        sha256.convert(utf8.encode(declaration)).toString(),
      );
    });

    test('the law hash is the SHA-256 of the law call', () {
      final law = _law('applyDiscount nested group expression body');
      const call = "law1('expression body', booleans(), (b) => b || !b)";
      expect(law.lawHash, sha256.convert(utf8.encode(call)).toString());
    });

    test('generators keep their source, and whether it is portable', () {
      final discount = _law(
        'applyDiscount a discount never raises the amount to pay',
      );
      expect(
        [for (final p in discount.parameters) p.generatorSource],
        ['integers()', 'integers(min: 0)'],
      );
      expect(
        [for (final p in discount.parameters) p.generatorPortable],
        [true, true],
      );
      final enums = _law('enums and model calls');
      expect(
        [
          for (final p in enums.parameters)
            (p.generatorSource, p.generatorPortable),
        ],
        [('enums(Promo.values)', true), ('localGenerator', false)],
      );
      // Declared in another test file: it compiles with this file's imports.
      final helper = _law('helper generator').parameters.single;
      expect(
        (helper.generatorSource, helper.generatorPortable),
        ('smallInts', true),
      );
    });

    test("the test file's imports, as written", () {
      expect(
        [for (final i in _law('every operator').imports) (i.uri, i.rest)],
        [
          ('package:laws/discount.dart', ''),
          ('package:laws/promo.dart', ''),
          ('package:laws/src/cart_math.dart', ' as math show twice, isEven'),
          ('package:sheriff/sheriff.dart', ''),
          ('package:test/test.dart', ''),
          ('helpers.dart', ''),
        ],
      );
    });
  });

  group('laws outside the subset', () {
    test('none of them parse', () {
      expect(_unsupported.laws, isEmpty);
    });

    /// Expects the law [name] to have exactly one diagnostic, on the line
    /// marked [key], for [construct], whose message contains [message].
    void expectOne(
      String name,
      String key, {
      required String construct,
      required String message,
    }) {
      final problems = _problems(name);
      expect(problems, hasLength(1), reason: '$problems');
      final problem = problems.single;
      expect(problem.file, 'test/unsupported_laws.dart');
      expect(problem.line, _markedLine('unsupported_laws.dart', key));
      expect(problem.column, greaterThan(0));
      expect(problem.construct, construct);
      expect(problem.message, contains(message));
    }

    test('a method call', () {
      expectOne(
        'method call',
        'method',
        construct: '.abs()',
        message: 'move the code into one',
      );
    });

    test('a getter', () {
      final problems = _problems('getter');
      expect([for (final p in problems) p.construct], ['.isEven', '.isOdd']);
      for (final problem in problems) {
        expect(problem.line, _markedLine('unsupported_laws.dart', 'getter'));
      }
    });

    test('/ suggests ~/', () {
      expectOne('slash', 'slash', construct: '/', message: 'Use `~/`');
    });

    test('a double parameter', () {
      expectOne(
        'double parameter',
        'double',
        construct: 'double x',
        message: 'int, bool or an enum declared in lib/',
      );
    });

    test('a string', () {
      expectOne(
        'string literal',
        'string',
        construct: 'string',
        message: 'is a string',
      );
    });

    test('a function from the SDK', () {
      expectOne(
        'sdk call',
        'sdk',
        construct: 'max()',
        message: 'comes from dart:math',
      );
    });

    test('a function with an optional parameter', () {
      expectOne(
        'optional parameter',
        'optional',
        construct: 'scaled()',
        message: 'only required positional parameters',
      );
    });

    test('a generic function', () {
      expectOne(
        'generic function',
        'generic',
        construct: 'identityOf()',
        message: 'is generic',
      );
    });

    test('a top-level variable', () {
      expectOne(
        'top-level variable',
        'variable',
        construct: 'limit',
        message: 'a top-level variable or getter',
      );
    });

    test('an assume after a local', () {
      expectOne(
        'assume after a local',
        'assume-order',
        construct: 'assume',
        message: 'Put every `assume(…);` line first',
      );
    });

    test('a local that is not final', () {
      expectOne(
        'var local',
        'var',
        construct: 'var m = n;',
        message: '`final`',
      );
    });

    test('another statement', () {
      expectOne(
        'other statement',
        'statement',
        construct: 'if (n > 0) return true;',
        message: 'top-level function in lib/',
      );
    });

    test('an interpolated description', () {
      final problem = _unsupported.unsupported.singleWhere(
        (u) => u.construct == 'description',
      );
      expect(problem.law, isNull);
      expect(
        problem.line,
        _markedLine('unsupported_laws.dart', 'interpolated'),
      );
      expect(problem.message, contains('string literal'));
    });

    test('a group with a computed description, reported once', () {
      final problem = _unsupported.unsupported.singleWhere(
        (u) => u.construct == 'group',
      );
      expect(problem.law, isNull);
      expect(problem.line, _markedLine('unsupported_laws.dart', 'group'));
      // The law inside isn't reported again.
      expect(
        _unsupported.unsupported.where(
          (u) => u.line == _markedLine('unsupported_laws.dart', 'group') + 1,
        ),
        isEmpty,
      );
    });

    test('a tear-off body', () {
      expectOne(
        'tear-off body',
        'tear-off',
        construct: 'check',
        message: 'not a function literal',
      );
    });

    test('a type test', () {
      expectOne('is expression', 'is', construct: 'is', message: 'type test');
    });

    test('a shift', () {
      expectOne('shift', 'shift', construct: '<<', message: '`<<`');
    });

    test('a list literal, and nothing more for the local that holds it', () {
      final problems = _problems('list literal');
      expect(
        [for (final p in problems) (p.line, p.construct)],
        [
          (_markedLine('unsupported_laws.dart', 'list'), 'list literal'),
          (_markedLine('unsupported_laws.dart', 'list-getter'), '.length'),
        ],
      );
    });

    test('an id another law in the run already has', () {
      expectOne(
        'every operator!',
        'duplicate',
        construct: 'id every_operator',
        message: 'test/supported_laws.dart:',
      );
    });

    test('an enum named like another law\'s enum', () {
      expectOne(
        'another Promo',
        'enum-clash',
        construct: 'Promo',
        message: 'from lib/promo.dart',
      );
    });

    test('two model functions with one name', () {
      expectOne(
        'two twices',
        'name-clash',
        construct: 'twice',
        message: 'lib/twice.dart',
      );
    });

    test('every problem in a law, without cascading', () {
      final problems = _problems('two problems');
      expect(
        [for (final p in problems) (p.line, p.construct)],
        [
          (_markedLine('unsupported_laws.dart', 'two-1'), '.sign'),
          (_markedLine('unsupported_laws.dart', 'two-2'), '/'),
        ],
      );
    });

    test('every diagnostic belongs to a law, or names why not', () {
      for (final problem in _unsupported.unsupported) {
        expect(problem.toString(), startsWith('test/unsupported_laws.dart:'));
        expect(problem.toJson().keys, [
          'law',
          'file',
          'line',
          'column',
          'construct',
          'message',
        ]);
      }
    });
  });

  test('a file that does not parse is target.syntax_error', () async {
    final package = _fixturePackage();
    addTearDown(() => package.deleteSync(recursive: true));
    final file = File(p.join(package.path, 'test', 'broken_test.dart'))
      ..writeAsStringSync('void main() {\n  law1(\n}\n');
    await expectLater(
      LawParser(package.path).parse([file.path]),
      throwsA(
        isA<DeputyException>()
            .having((e) => e.code, 'code', ErrorCode.targetSyntaxError)
            .having(
              (e) => e.message,
              'message',
              startsWith("test/broken_test.dart doesn't parse. Line"),
            ),
      ),
    );
  });
}
