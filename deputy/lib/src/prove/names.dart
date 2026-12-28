/// How Dart names become Lean names (spec §7.1, §7.2).
library;

/// The law id for a law's full [name] (spec §7.1): lowercased, each run of
/// characters outside `[a-z0-9]` replaced by `_`, `_` trimmed from both
/// ends, and `law_` in front when that leaves nothing or starts with a digit.
///
/// `'applyDiscount never raises'` gives `applydiscount_never_raises`.
String lawId(String name) {
  final id = name
      .toLowerCase()
      .replaceAll(RegExp('[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  if (id.isEmpty) return 'law';
  return RegExp('^[0-9]').hasMatch(id) ? 'law_$id' : id;
}

/// [text] in UpperCamelCase, split on `_`: `cart_math` gives `CartMath`, and
/// `discount_never_raises` gives `DiscountNeverRaises`. A segment keeps the
/// case of its other letters, so `applyDiscount` gives `ApplyDiscount`.
String upperCamel(String text) => text
    .split('_')
    .where((s) => s.isNotEmpty)
    .map((s) => s[0].toUpperCase() + s.substring(1))
    .join();

/// The Lean module that models the Dart [library], a path relative to the
/// package root under `lib/` (spec §7.2): `lib/src/cart_math.dart` gives
/// `Models.Src.CartMath`.
String modelModule(String library) {
  assert(library.startsWith('lib/') && library.endsWith('.dart'));
  final path = library.substring('lib/'.length, library.length - 5);
  return ['Models', ...path.split('/').map(upperCamel)].join('.');
}

/// The file of a Lean [module], relative to `proofs/`:
/// `Models.Discount` gives `Models/Discount.lean`.
String moduleFile(String module) => '${module.replaceAll('.', '/')}.lean';

/// [name] as one Lean name component: as it is when it's a plain Lean
/// identifier and not a keyword, otherwise in `«»` (spec §7.2).
String leanIdent(String name) =>
    _plain.hasMatch(name) && !_keywords.contains(name) ? name : '«$name»';

final _plain = RegExp(r"^[A-Za-z_][A-Za-z0-9_']*$");

/// Lean 4's keywords and the commands that would read a bare name as
/// syntax. A Dart identifier among them is written in `«»`.
const _keywords = {
  'at',
  'by',
  'calc',
  'deriving',
  'do',
  'else',
  'end',
  'fun',
  'for',
  'from',
  'have',
  'if',
  'import',
  'in',
  'instance',
  'let',
  'match',
  'mut',
  'namespace',
  'nomatch',
  'open',
  'show',
  'section',
  'suffices',
  'then',
  'theorem',
  'this',
  'try',
  'universe',
  'unless',
  'variable',
  'where',
  'with',
  'def',
  'example',
  'abbrev',
  'axiom',
  'structure',
  'class',
  'inductive',
  'return',
  'mutual',
  'termination_by',
  'decreasing_by',
  'local',
  'scoped',
  'private',
  'protected',
  'noncomputable',
  'partial',
  'unsafe',
  'opaque',
  'sorry',
  'Type',
  'Prop',
  'Sort',
  'λ',
  'forall',
  'exists',
};
