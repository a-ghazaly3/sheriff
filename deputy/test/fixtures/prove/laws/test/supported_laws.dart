// Laws in the subset (spec §7.1), for test/prove/parser_test.dart.
import 'package:laws/discount.dart';
import 'package:laws/promo.dart';
import 'package:laws/src/cart_math.dart' as math show twice, isEven;
import 'package:sheriff/sheriff.dart';
import 'package:test/test.dart';

import 'helpers.dart';

final localGenerator = integers(min: 0);

void main() {
  group('applyDiscount', () {
    law2(
      'a discount never raises the amount to pay',
      integers(),
      integers(min: 0),
      (subtotal, discount) {
        assume(discount >= 0);
        assume(subtotal >= 0);
        return applyDiscount(subtotal, discount) <= subtotal;
      },
      labels: ['subtotal', 'discount'],
    );

    group('nested '
        'group', () {
      law1('expression body', booleans(), (b) => b || !b);
    });
  });

  law3('every operator', integers(), integers(), booleans(), (a, b, c) {
    assume(b != 0);
    final sum = a + b - a * b;
    final int quotient = a ~/ b % 7;
    final negated = -a;
    final picked = c ? sum : quotient;
    return (sum < quotient || sum <= quotient || sum > negated) &&
        (sum >= picked) == !c &&
        negated != -9223372036854775808 &&
        picked == 0x10;
  });

  law2('enums and model calls', enums(Promo.values), localGenerator, (
    promo,
    price,
  ) {
    final off = promoOff(promo, math.twice(price));
    final again = math.twice(promoOff(promoFor(math.isEven(price)), price));
    return promo == Promo.free || promo != promoFor(false) || off <= again;
  });

  law1('helper generator', smallInts, (n) => n == n);
}
