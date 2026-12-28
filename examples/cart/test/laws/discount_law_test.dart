// The discount law that `deputy prove` proves (spec §7.10). Its model and
// proof are in proofs/; `deputy verify --proofs` checks they still hold.
import 'package:cart/discount.dart';
import 'package:sheriff/sheriff.dart';
import 'package:test/test.dart';

void main() {
  group('applyDiscount', () {
    law2(
      'a discount never raises the amount to pay',
      integers(),
      integers(min: 0),
      (subtotal, discount) {
        assume(discount >= 0);
        // Without this, the law is false at the smallest int: subtracting
        // wraps around (see properties/README.md).
        assume(subtotal >= 0);
        return applyDiscount(subtotal, discount) <= subtotal;
      },
      labels: ['subtotal', 'discount'],
    );
  });
}
