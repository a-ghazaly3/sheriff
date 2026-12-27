import '../core/case.dart';
import '../core/test_case.dart';
import 'distinct.dart';
import 'generator.dart';
import 'misuse.dart';

/// A generator of `int`s from [min] to [max], both inclusive.
///
/// A missing bound means no limit on that side. Random cases favour edge
/// values: the bounds and the values next to them, -1, 0, 1, and powers of
/// two. On the web (JS), unbounded draws stay within ±2^53, where JS numbers
/// are exact.
///
/// - **Shrinks toward** 0, or the bound nearest 0.
/// - **Bounds** read like `integers 1–5`.
///
/// ```dart
/// final level = t.draw(integers(min: 1, max: 5), label: 'level');
/// ```
///
/// Throws an [ArgumentError] when [min] is greater than [max]. The message
/// gives the corrected call.
///
/// Wherever an int meets arithmetic, check the whole type and the documented
/// range as a pair, from `example/whole_type_and_range.dart`:
///
/// {@example /example/whole_type_and_range.dart}
Generator<int> integers({int? min, int? max}) {
  if (min != null && max != null && min > max) {
    misuse(
      'integers(min: $min, max: $max): min is greater than max.',
      'integers(min: $max, max: $min)',
    );
  }
  return _Integers(min, max);
}

/// A generator of decimal numbers with [scale] digits after the point, as
/// `double`s, from [min] to [max], both inclusive: with the default scale
/// of 2, amounts such as `12.34` or `0.07`.
///
/// It draws a whole number of units of `10^-scale` (cents, for a scale of
/// 2) and divides it by `10^scale`, so each value is the `double` nearest
/// that decimal, as parsing it would give, and its `toString()` reads as the
/// decimal. Arithmetic on such values goes wrong the way money in `double`s
/// does: `0.1 + 0.2 != 0.3`, and `(1.005 * 100).round()` is 100. Use it to
/// test code that stores amounts in `double`s, or converts them to and from
/// whole cents.
///
/// A missing bound allows up to 15 significant digits on that side, the
/// most a `double` holds for every decimal. Random cases favour edge
/// values, as [integers] does, counted in units.
///
/// - **Shrinks toward** 0, or the bound nearest 0, a unit at a time.
/// - **Bounds** read like `decimals(scale: 2) 0.00–100.00`.
///
/// ```dart
/// final amount = t.draw(decimals(min: 0, max: 10000), label: 'amount');
/// expect(toCents(amount), (amount * 100).round());
/// ```
///
/// Throws an [ArgumentError] when [scale] is outside 0 to 15, when [min] is
/// greater than [max], or when no multiple of `10^-scale` lies between them.
Generator<double> decimals({int scale = 2, num? min, num? max}) {
  if (scale < 0 || scale > 15) {
    misuse(
      'decimals(scale: $scale): scale is the number of digits after the '
          'point, from 0 to 15.',
      'decimals(scale: 2)',
    );
  }
  if (min != null && max != null && min > max) {
    misuse(
      'decimals(min: $min, max: $max): min is greater than max.',
      'decimals(min: $max, max: $min)',
    );
  }
  final unit = _powersOfTen[scale];
  // Units: whole multiples of 10^-scale, at most 15 digits.
  const most = 999999999999999;
  int units(num bound, {required bool up}) {
    final scaled = bound * unit;
    if (scaled.isNaN || scaled.abs() > most) {
      misuse(
        'decimals(scale: $scale, …): the bound $bound has more than 15 '
            'significant digits at this scale, more than a double holds '
            'exactly.',
        'decimals(scale: $scale, min: ${-most / unit}, max: ${most / unit})',
      );
    }
    // Rounded to the nearest unit first, so a bound like 0.07 that reads
    // as 7.000000000000001 cents still counts as 7.
    final nearest = scaled.round();
    if ((scaled - nearest).abs() < 1e-6) return nearest;
    return up ? scaled.ceil() : scaled.floor();
  }

  final low = min == null ? -most : units(min, up: true);
  final high = max == null ? most : units(max, up: false);
  if (low > high) {
    misuse(
      'decimals(scale: $scale, min: $min, max: $max): no number with $scale '
          'digits after the point lies between min and max.',
      'decimals(scale: $scale, min: $min, '
          'max: ${(low / unit).toStringAsFixed(scale)})',
    );
  }
  return _Decimals(scale, low, high, given: min != null || max != null);
}

/// 10^0 to 10^15, exactly.
const _powersOfTen = [
  1,
  10,
  100,
  1000,
  10000,
  100000,
  1000000,
  10000000,
  100000000,
  1000000000,
  10000000000,
  100000000000,
  1000000000000,
  10000000000000,
  100000000000000,
  1000000000000000,
];

final class _Decimals extends Generator<double> implements CountsValues {
  const _Decimals(this.scale, this.low, this.high, {required this.given});

  final int scale;

  /// The bounds in units of 10^-scale.
  final int low;
  final int high;

  /// Whether a bound was given, for [bounds].
  final bool given;

  @override
  double generate(TestCase t) =>
      ConcreteTestCase.of(t).drawInteger(min: low, max: high) /
      _powersOfTen[scale];

  @override
  int? get distinctValues {
    final span = high - low;
    return span >= manyValues ? null : span + 1;
  }

  String _text(int units) =>
      (units / _powersOfTen[scale]).toStringAsFixed(scale);

  @override
  String get bounds => given
      ? 'decimals(scale: $scale) ${_text(low)}–${_text(high)}'
      : 'decimals(scale: $scale)';
}

/// A generator of `bool`s.
///
/// - **Shrinks toward** `false`.
///
/// ```dart
/// final enabled = t.draw(booleans(), label: 'enabled');
/// ```
Generator<bool> booleans() => const _Booleans();

/// A generator of `double`s from [min] to [max], both inclusive.
///
/// A missing bound means no limit on that side. [allowNaN] and
/// [allowInfinity] say whether NaN and the infinities can be drawn. When
/// left out, each is `true` if its matching bound is missing and `false`
/// otherwise: NaN only when neither bound is given, and an infinity only on
/// a side with no bound. Random cases favour edge values: 0.0, -0.0, ±1, the
/// bounds, `double.minPositive`, `double.maxFinite`, and NaN and ±∞ when
/// allowed.
///
/// - **Shrinks toward** 0.0, then whole numbers.
///
/// ```dart
/// final ratio = t.draw(doubles(min: 0, max: 1), label: 'ratio');
/// ```
///
/// Throws an [ArgumentError] when [min] is greater than [max].
Generator<double> doubles({
  double? min,
  double? max,
  bool? allowNaN,
  bool? allowInfinity,
}) {
  if ((min != null && min.isNaN) || (max != null && max.isNaN)) {
    misuse(
      'doubles(min: ${showDouble(min)}, max: ${showDouble(max)}): a bound is NaN.',
      'doubles(min: 0, max: 1)',
    );
  }
  if (min != null && max != null && min > max) {
    misuse(
      'doubles(min: ${showDouble(min)}, max: ${showDouble(max)}): '
          'min is greater than max.',
      'doubles(min: ${showDouble(max)}, max: ${showDouble(min)})',
    );
  }
  final nan = allowNaN ?? (min == null && max == null);
  final infinity = allowInfinity ?? (min == null || max == null);
  return _Doubles(min, max, nan, infinity);
}

/// A generator of `BigInt`s from [min] to [max], both inclusive.
///
/// A missing bound means no limit on that side, and an unbounded side
/// reaches about 2^256. Draws are exact on every platform. Random cases mix
/// magnitudes below 2^53 with wider ones, and favour edge values such as 0,
/// 1, powers of two and the bounds.
///
/// - **Shrinks toward** 0, or the bound nearest 0. A failure that holds
///   below 2^53 shrinks to the smallest failing value. One that needs more
///   shrinks to the smallest failing bit length, so within a factor of 2.
/// - **Bounds** read like `bigInts 0–255`.
///
/// ```dart
/// final balance = t.draw(bigInts(min: BigInt.zero), label: 'balance');
/// ```
///
/// Throws an [ArgumentError] when [min] is greater than [max]. The message
/// gives the corrected call.
Generator<BigInt> bigInts({BigInt? min, BigInt? max}) {
  if (min != null && max != null && min > max) {
    misuse(
      'bigInts(min: $min, max: $max): min is greater than max.',
      "bigInts(min: BigInt.parse('$max'), max: BigInt.parse('$min'))",
    );
  }
  return _BigInts(min, max);
}

final class _BigInts extends Generator<BigInt> implements CountsValues {
  const _BigInts(this.min, this.max);

  final BigInt? min;
  final BigInt? max;

  /// The most bits an unbounded side draws.
  static const _maxBits = 256;
  static const _limbMax = 0xFFFFFFFF;

  /// 2^53 − 1: the largest magnitude one `int` draw holds on every platform.
  static const _smallMax = 9007199254740991;
  static final _smallLimit = BigInt.from(_smallMax);

  /// 2^52: the low bits a wide magnitude needs.
  static const _wideFrom = 4503599627370496;

  /// 0, or the bound nearest 0 when 0 is outside the range.
  BigInt get _origin {
    final low = min;
    final high = max;
    if (low != null && low > BigInt.zero) return low;
    if (high != null && high < BigInt.zero) return high;
    return BigInt.zero;
  }

  @override
  BigInt generate(TestCase t) {
    final c = ConcreteTestCase.of(t);
    final low = min;
    final high = max;
    if (low == null || high == null) {
      c.noteUnboundedDraw('give `min` and `max`');
    }
    final origin = _origin;
    final below = low == null ? null : origin - low;
    final above = high == null ? null : high - origin;
    final canGoDown = below == null || below > BigInt.zero;
    final canGoUp = above == null || above > BigInt.zero;
    final bool down;
    if (canGoDown && canGoUp) {
      // An int choice, not a boolean, so the shrinker can flip it.
      down = c.drawInteger(min: 0, max: 1) == 1;
    } else {
      down = canGoDown;
    }
    final magnitude = _magnitude(c, down ? below : above);
    return down ? origin - magnitude : origin + magnitude;
  }

  /// A magnitude from 0 to [limit], or below 2^256 when [limit] is null.
  ///
  /// Up to 2^53 − 1 it's one `int` draw, which shrinks exactly. Past that,
  /// the low 53 bits come first, then a 0-or-1 choice for wide. A wide
  /// magnitude adds a bit length and the bits between the low 53 and the top
  /// bit, and counts only while the low bits are at least 2^52 (spec §2.4).
  /// So when the shrinker binary-searches the low bits below 2^52, the wide
  /// part drops away and the search finds the smallest small value that
  /// fails.
  BigInt _magnitude(ConcreteTestCase c, BigInt? limit) {
    if (limit != null && limit <= _smallLimit) {
      return BigInt.from(c.drawInteger(min: 0, max: limit.toInt()));
    }
    final lowInt = c.drawInteger(min: 0, max: _smallMax);
    var low = BigInt.from(lowInt);
    // Wide one time in eight, and only with the low bits' top bit set.
    final wide = lowInt >= _wideFrom &&
        c.drawInteger(
              min: 0,
              max: 1,
              choose: (prng) => prng.nextBelow(8) == 0 ? 1 : 0,
            ) ==
            1;
    if (!wide) return low;
    final maxBits = limit?.bitLength ?? _maxBits;
    final bits = c.drawInteger(min: 54, max: maxBits);
    final top = BigInt.one << (bits - 1);
    // At the limit's own bit length, the rest stays at or below its rest.
    final restLimit = bits == maxBits && limit != null ? limit - top : null;
    final highLimit = restLimit == null ? null : restLimit >> 53;
    final highBits = bits - 1 - 53;
    final high = highBits == 0 ? BigInt.zero : _rest(c, highBits, highLimit);
    if (restLimit != null && high == highLimit) {
      final lowLimit = restLimit & _smallLimit;
      if (low > lowLimit) low = lowLimit;
    }
    return top + (high << 53) + low;
  }

  /// A value below 2^[bits], or at most [limit], as 32-bit limbs from the
  /// most significant down.
  BigInt _rest(ConcreteTestCase c, int bits, BigInt? limit) {
    final count = (bits + 31) ~/ 32;
    final topBits = bits - 32 * (count - 1);
    final limbs = limit == null ? null : _limbs(limit, count);
    var tight = limbs != null;
    var value = BigInt.zero;
    for (var i = 0; i < count; i++) {
      final free = i == 0 ? _limbMax >>> (32 - topBits) : _limbMax;
      final max = tight ? limbs![i] : free;
      final limb = c.drawInteger(min: 0, max: max);
      tight = tight && limb == limbs![i];
      value = (value << 32) | BigInt.from(limb);
    }
    return value;
  }

  /// The [count] 32-bit limbs of [value], most significant first.
  static List<int> _limbs(BigInt value, int count) {
    final mask = BigInt.from(_limbMax);
    return [
      for (var i = count - 1; i >= 0; i--) ((value >> (32 * i)) & mask).toInt(),
    ];
  }

  @override
  int? get distinctValues {
    final low = min;
    final high = max;
    if (low == null || high == null) return null;
    final span = high - low;
    return span >= BigInt.from(manyValues) ? null : span.toInt() + 1;
  }

  @override
  String get bounds {
    if (min != null && max != null) return 'bigInts $min–$max';
    if (min != null) return 'bigInts from $min';
    if (max != null) return 'bigInts up to $max';
    return 'bigInts';
  }
}

final class _Integers extends Generator<int> implements CountsValues {
  const _Integers(this.min, this.max);

  final int? min;
  final int? max;

  @override
  int generate(TestCase t) {
    final c = ConcreteTestCase.of(t);
    if (min == null || max == null) {
      c.noteUnboundedDraw('give `min` and `max`');
    }
    return c.drawInteger(min: min, max: max);
  }

  @override
  int? get distinctValues {
    final low = min;
    final high = max;
    if (low == null || high == null) return null;
    // high - low wraps past 2^63 - 1, and then reads as negative.
    final span = high - low;
    return span < 0 || span >= manyValues ? null : span + 1;
  }

  @override
  String get bounds {
    if (min != null && max != null) return 'integers $min–$max';
    if (min != null) return 'integers from $min';
    if (max != null) return 'integers up to $max';
    return 'integers';
  }
}

final class _Booleans extends Generator<bool> implements CountsValues {
  const _Booleans();

  @override
  bool generate(TestCase t) => ConcreteTestCase.of(t).drawBoolean();

  @override
  int get distinctValues => 2;

  @override
  String get bounds => 'booleans';
}

final class _Doubles extends Generator<double> {
  const _Doubles(this.min, this.max, this.allowNaN, this.allowInfinity);

  final double? min;
  final double? max;
  final bool allowNaN;
  final bool allowInfinity;

  @override
  double generate(TestCase t) {
    final c = ConcreteTestCase.of(t);
    c.noteUnboundedDraw('doubles are not exhaustible');
    return c.drawFloat(
      min: min,
      max: max,
      allowNaN: allowNaN,
      allowInfinity: allowInfinity,
    );
  }

  @override
  String get bounds {
    if (min != null && max != null) {
      return 'doubles ${showDouble(min)}–${showDouble(max)}';
    }
    if (min != null) return 'doubles from ${showDouble(min)}';
    if (max != null) return 'doubles up to ${showDouble(max)}';
    return 'doubles';
  }
}

/// A double printed the same way on the VM, JS and wasm.
///
/// JS's `toString` drops the decimal point of a whole number, so `0.0`
/// would read `0`. Bounds text and misuse messages keep the `.0`.
