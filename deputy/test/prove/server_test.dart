import 'package:deputy/src/prove/project.dart';
import 'package:deputy/src/prove/server.dart';
import 'package:test/test.dart';

import 'shop_fixture.dart';

void main() {
  group('serverLean', () {
    final server = serverLean([discountLaw(), goldLaw]);

    test('starts with the generated header and imports the models', () {
      expect(server.split('\n').take(5), [
        generatedHeader,
        'import Lean.Data.Json',
        'import Generated.Statements',
        'import Models.Discount',
        'import Models.Pricing',
      ]);
    });

    test('serves each model function once, with decoded arguments', () {
      expect(
        server,
        contains(
          '  | "Models.Discount.applyDiscount", #[a0, a1] => do\n'
          '    return Server.encodeInt (Models.Discount.applyDiscount '
          '(← Server.decodeInt a0) (← Server.decodeInt a1))',
        ),
      );
      expect(
        '"Models.Discount.applyDiscount", #['.allMatches(server),
        hasLength(1),
      );
      expect(
        server,
        contains(
          '(Models.Pricing.price (← Server.decodeEnum_Tier a0) '
          '(← Server.decodeInt a1) (← Server.decodeBool a2))',
        ),
      );
    });

    test('serves Assume and Check of each law, applied to the models', () {
      expect(
        server,
        contains(
          '  | "Assume.discount_never_raises", #[a0, a1] => do\n'
          '    return Server.encodeBool (Assume.discount_never_raises '
          'Models.Discount.applyDiscount (← Server.decodeInt a0) '
          '(← Server.decodeInt a1))',
        ),
      );
      expect(
        server,
        contains(
          'Server.encodeBool (Check.gold_never_costs_more '
          'Models.Pricing.price (← Server.decodeEnum_Tier a0)',
        ),
      );
    });

    test('decodes and encodes enums by their Dart names', () {
      expect(
        server,
        contains(
          'def decodeEnum_Tier (s : String) : Except String Types.Tier :=\n'
          '  match s with\n'
          '  | "basic" => Except.ok Types.Tier.basic\n'
          '  | "gold" => Except.ok Types.Tier.gold\n',
        ),
      );
      expect(
        server,
        contains(
          'def encodeEnum_Tier : Types.Tier → String\n'
          '  | Types.Tier.basic => "basic"\n'
          '  | Types.Tier.gold => "gold"\n',
        ),
      );
    });

    test('answers an unknown function with an error', () {
      expect(server, contains('  | _, _ => Except.error'));
    });

    test('with no laws, serves nothing but still builds', () {
      final empty = serverLean(const []);
      expect(empty, isNot(contains('import Models')));
      expect(empty, contains('def main : IO Unit'));
    });
  });
}
