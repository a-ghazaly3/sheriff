// Laws outside the subset (spec §7.1), for test/prove/parser_test.dart. A
// line `// unsupported: <key>` marks the line after it, where the parser
// reports a diagnostic.
import 'dart:math' show max;

import 'package:laws/other_promo.dart' as other;
import 'package:laws/src/cart_math.dart';
import 'package:laws/twice.dart' as plain;
import 'package:sheriff/sheriff.dart';
import 'package:test/test.dart';

bool check(int n) => n == n;

void main() {
  law1('method call', integers(), (n) {
    // unsupported: method
    return n.abs() >= 0;
  });

  // unsupported: getter
  law1('getter', integers(), (n) => n.isEven || n.isOdd);

  law2('slash', integers(), integers(), (a, b) {
    assume(b != 0);
    // unsupported: slash
    return a / b == 0;
  });

  // unsupported: double
  law1('double parameter', doubles(), (x) => x == x);

  law1('string literal', integers(), (n) {
    // unsupported: string
    final text = 'n';
    return n == n;
  });

  law2('sdk call', integers(), integers(), (a, b) {
    // unsupported: sdk
    return max(a, b) >= a;
  });

  law1('optional parameter', integers(), (n) {
    // unsupported: optional
    return scaled(n) == n;
  });

  law1('generic function', integers(), (n) {
    // unsupported: generic
    return identityOf(n) == n;
  });

  law1('top-level variable', integers(), (n) {
    // unsupported: variable
    return n <= limit;
  });

  law1('assume after a local', integers(), (n) {
    final m = n + 1;
    // unsupported: assume-order
    assume(m > 0);
    return m > n;
  });

  law1('var local', integers(), (n) {
    // unsupported: var
    var m = n;
    return m == n;
  });

  law1('other statement', integers(), (n) {
    // unsupported: statement
    if (n > 0) return true;
    return n <= 0;
  });

  final suffix = 'computed';
  // unsupported: interpolated
  law1('interpolated $suffix', integers(), (n) => n == n);

  // unsupported: group
  group(suffix, () {
    law1('inside a computed group', integers(), (n) => n == n);
  });

  // unsupported: tear-off
  law1('tear-off body', integers(), check);

  // unsupported: is
  law1('is expression', integers(), (n) => n is int);

  law2('shift', integers(), integers(), (a, b) {
    // unsupported: shift
    return a << 1 == b;
  });

  law1('list literal', integers(), (n) {
    // unsupported: list
    final xs = [n];
    // unsupported: list-getter
    return xs.length == 1;
  });

  // unsupported: duplicate
  law1('every operator!', integers(), (n) => n == n);

  // unsupported: enum-clash
  law1('another Promo', enums(other.Promo.values), (p) => p == p);

  law1('two twices', integers(), (n) {
    // unsupported: name-clash
    return twice(n) == plain.twice(n);
  });

  law2('two problems', integers(), integers(), (a, b) {
    // unsupported: two-1
    final c = a.sign;
    // unsupported: two-2
    return c / b > 0;
  });
}
