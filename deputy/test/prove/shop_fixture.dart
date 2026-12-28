/// A small package, `shop`, with two laws built by hand as the parser would
/// build them (spec §7.1), and the Lean the translator would write for them
/// (spec §7.3), for the model server and refinement tests.
library;

import 'dart:io';

import 'package:deputy/src/prove/law.dart';
import 'package:path/path.dart' as p;

const discountSource = '''
/// The amount left to pay after taking [discount] off [subtotal].
int applyDiscount(int subtotal, int discount) {
  if (discount <= 0) return subtotal;
  return subtotal - discount;
}
''';

const pricingSource = '''
enum Tier { basic, gold }

/// What [tier] pays for [amount]: gold pays half, and a [member] one less.
int price(Tier tier, int amount, bool member) {
  final base = tier == Tier.gold ? amount ~/ 2 : amount;
  return member ? base - 1 : base;
}
''';

const lawsSource = '''
import 'package:sheriff/sheriff.dart';
import 'package:shop/discount.dart';
import 'package:shop/pricing.dart';
import 'package:test/test.dart';

void main() {
  law2('discount never raises', integers(min: 0), integers(),
      (discount, subtotal) {
    assume(discount >= 0);
    assume(subtotal >= 0);
    return applyDiscount(subtotal, discount) <= subtotal;
  });

  law3('gold never costs more', enums(Tier.values),
      integers(min: 0, max: 1000), booleans(), (tier, amount, member) {
    assume(amount >= 0);
    final base = price(Tier.basic, amount, member);
    return price(tier, amount, member) <= base;
  });
}
''';

const _imports = [
  LawImport('package:sheriff/sheriff.dart', ''),
  LawImport('package:shop/discount.dart', ''),
  LawImport('package:shop/pricing.dart', ''),
  LawImport('package:test/test.dart', ''),
];

const tier = EnumType('Tier', ['basic', 'gold'], library: 'lib/pricing.dart');

const applyDiscount = ModelFunction(
  name: 'applyDiscount',
  library: 'lib/discount.dart',
  parameters: [IntType(), IntType()],
  returns: IntType(),
  sourceHash: 'd1',
);

const price = ModelFunction(
  name: 'price',
  library: 'lib/pricing.dart',
  parameters: [tier, IntType(), BoolType()],
  returns: IntType(),
  sourceHash: 'p1',
);

const _subtotal = Reference('subtotal', IntType());
const _discount = Reference('discount', IntType());

/// `discount never raises`, with `assume(subtotal >= 0)` when
/// [nonNegative], without it otherwise: then it fails at the smallest int.
Law discountLaw({bool nonNegative = true}) => Law(
  id: 'discount_never_raises',
  name: 'discount never raises',
  file: 'test/laws_test.dart',
  line: 7,
  parameters: const [
    LawParameter(
      name: 'discount',
      type: IntType(),
      generatorSource: 'integers(min: 0)',
      generatorPortable: true,
    ),
    LawParameter(
      name: 'subtotal',
      type: IntType(),
      generatorSource: 'integers()',
      generatorPortable: true,
    ),
  ],
  assumptions: [
    const Sourced(
      Binary(BinaryOp.greaterOrEqual, _discount, IntLiteral(0)),
      'discount >= 0',
    ),
    if (nonNegative)
      const Sourced(
        Binary(BinaryOp.greaterOrEqual, _subtotal, IntLiteral(0)),
        'subtotal >= 0',
      ),
  ],
  locals: const [],
  result: const Sourced(
    Binary(
      BinaryOp.lessOrEqual,
      Call(applyDiscount, [_subtotal, _discount]),
      _subtotal,
    ),
    'applyDiscount(subtotal, discount) <= subtotal',
  ),
  models: const [applyDiscount],
  lawHash: 'l1',
  imports: _imports,
);

const _tier = Reference('tier', tier);
const _amount = Reference('amount', IntType());
const _member = Reference('member', BoolType());

/// `gold never costs more`: an enum, a bool, `~/` in the model and a local.
const goldLaw = Law(
  id: 'gold_never_costs_more',
  name: 'gold never costs more',
  file: 'test/laws_test.dart',
  line: 14,
  parameters: [
    LawParameter(
      name: 'tier',
      type: tier,
      generatorSource: 'enums(Tier.values)',
      generatorPortable: true,
    ),
    LawParameter(
      name: 'amount',
      type: IntType(),
      generatorSource: 'integers(min: 0, max: 1000)',
      generatorPortable: true,
    ),
    LawParameter(
      name: 'member',
      type: BoolType(),
      generatorSource: 'booleans()',
      generatorPortable: true,
    ),
  ],
  assumptions: [
    Sourced(
      Binary(BinaryOp.greaterOrEqual, _amount, IntLiteral(0)),
      'amount >= 0',
    ),
  ],
  locals: [
    LawLocal(
      'base',
      Call(price, [EnumValue(tier, 'basic'), _amount, _member]),
      'final base = price(Tier.basic, amount, member);',
    ),
  ],
  result: Sourced(
    Binary(
      BinaryOp.lessOrEqual,
      Call(price, [_tier, _amount, _member]),
      Reference('base', IntType()),
    ),
    'price(tier, amount, member) <= base',
  ),
  models: [price],
  lawHash: 'l2',
  imports: _imports,
);

/// What the translator writes for [discountLaw] and [goldLaw] (spec §7.3),
/// by hand until the translator lands.
const generatedLean = <String, String>{
  'Generated/Types.lean': '''
import Sheriff.Prelude

inductive Types.Tier where
  | basic
  | gold
  deriving DecidableEq, Repr
''',
  'Generated/Statements.lean': '''
import Sheriff.Prelude
import Generated.Types

set_option linter.unusedVariables false

def Assume.discount_never_raises (applyDiscount : Int64 → Int64 → Int64)
    (discount subtotal : Int64) : Bool :=
  decide (discount ≥ (0 : Int64)) && decide (subtotal ≥ (0 : Int64))

def Check.discount_never_raises (applyDiscount : Int64 → Int64 → Int64)
    (discount subtotal : Int64) : Bool :=
  decide (applyDiscount subtotal discount ≤ subtotal)

def Assume.gold_never_costs_more (price : Types.Tier → Int64 → Bool → Int64)
    (tier : Types.Tier) (amount : Int64) (member : Bool) : Bool :=
  decide (amount ≥ (0 : Int64))

def Check.gold_never_costs_more (price : Types.Tier → Int64 → Bool → Int64)
    (tier : Types.Tier) (amount : Int64) (member : Bool) : Bool :=
  let base := price Types.Tier.basic amount member
  decide (price tier amount member ≤ base)
''',
};

/// Models that match the Dart code.
const goodModels = <String, String>{
  'Models/Discount.lean': '''
import Sheriff.Prelude

namespace Models.Discount

def applyDiscount (subtotal discount : Int64) : Int64 :=
  if discount ≤ 0 then subtotal else subtotal - discount

end Models.Discount
''',
  'Models/Pricing.lean': '''
import Sheriff.Prelude
import Generated.Types

namespace Models.Pricing

def price (tier : Types.Tier) (amount : Int64) (member : Bool) : Int64 :=
  let base := if tier = Types.Tier.gold then Sheriff.dartDiv amount 2 else amount
  if member then base - 1 else base

end Models.Pricing
''',
};

/// A model of `applyDiscount` with a wrong branch: a discount of 1 is
/// ignored.
const plantedDiscountModel = '''
import Sheriff.Prelude

namespace Models.Discount

def applyDiscount (subtotal discount : Int64) : Int64 :=
  if discount ≤ 1 then subtotal else subtotal - discount

end Models.Discount
''';

/// Creates the `shop` package in [root], with sheriff from this checkout as
/// a path dependency, and resolves it offline.
Future<void> createShop(String root) async {
  final sheriff = p.normalize(p.absolute('..', 'sheriff'));
  final files = {
    'pubspec.yaml':
        '''
name: shop
publish_to: none
environment:
  sdk: ^3.11.0
dev_dependencies:
  sheriff:
    path: $sheriff
  test: ^1.25.6
''',
    'lib/discount.dart': discountSource,
    'lib/pricing.dart': pricingSource,
    'test/laws_test.dart': lawsSource,
  };
  for (final MapEntry(key: path, value: content) in files.entries) {
    File(p.join(root, path))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }
  final result = await Process.run('dart', [
    'pub',
    'get',
    '--offline',
  ], workingDirectory: root);
  if (result.exitCode != 0) {
    throw StateError('pub get failed: ${result.stderr}${result.stdout}');
  }
}
