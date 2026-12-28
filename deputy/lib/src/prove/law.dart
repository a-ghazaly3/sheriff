/// The laws `deputy prove` works on, as the parser reads them (spec §7.1).
///
/// The parser (`parser.dart`) builds these from Dart source. The translator,
/// the gate and the refinement check read them, and never Dart source.
library;

import 'names.dart';

/// The type of a law's parameter, local, or a model function's parameter or
/// result: the types the law subset allows (spec §7.1).
sealed class LawType {
  const LawType();

  /// The Lean type it becomes (spec §7.2).
  String get lean;

  /// How the generated refinement test draws every value of it (spec §7.6),
  /// with [prefix] as the import prefix of the enum's library.
  String fullRangeGenerator(String prefix);
}

/// Dart's `int`, as Lean's `Int64`: 64-bit, wrapping like the VM.
final class IntType extends LawType {
  const IntType();

  @override
  String get lean => 'Int64';

  @override
  String fullRangeGenerator(String prefix) => 'integers()';

  @override
  bool operator ==(Object other) => other is IntType;

  @override
  int get hashCode => (IntType).hashCode;

  @override
  String toString() => 'int';
}

/// Dart's `bool`, as Lean's `Bool`.
final class BoolType extends LawType {
  const BoolType();

  @override
  String get lean => 'Bool';

  @override
  String fullRangeGenerator(String prefix) => 'booleans()';

  @override
  bool operator ==(Object other) => other is BoolType;

  @override
  int get hashCode => (BoolType).hashCode;

  @override
  String toString() => 'bool';
}

/// An enum declared in the package's `lib/`, as an inductive type in
/// `Generated/Types.lean`.
final class EnumType extends LawType {
  const EnumType(this.name, this.values, {required this.library});

  /// The enum's Dart name, e.g. `Promo`.
  final String name;

  /// Its values' names, in declaration order.
  final List<String> values;

  /// The library that declares it, relative to the package root, e.g.
  /// `lib/cart.dart`.
  final String library;

  @override
  String get lean => 'Types.${leanIdent(name)}';

  /// The Lean constant for [value], e.g. `Types.Promo.half`.
  String leanValue(String value) => '$lean.${leanIdent(value)}';

  @override
  String fullRangeGenerator(String prefix) => 'enums($prefix.$name.values)';

  @override
  bool operator ==(Object other) =>
      other is EnumType && other.name == name && other.library == library;

  @override
  int get hashCode => Object.hash(name, library);

  @override
  String toString() => name;
}

/// A function a law calls, which the agent models in Lean (spec §7.1).
final class ModelFunction {
  const ModelFunction({
    required this.name,
    required this.library,
    required this.parameters,
    required this.returns,
    required this.sourceHash,
  });

  /// Its Dart name, e.g. `applyDiscount`.
  final String name;

  /// The library that declares it, relative to the package root, with `/`
  /// separators, e.g. `lib/discount.dart`.
  final String library;

  final List<LawType> parameters;
  final LawType returns;

  /// SHA-256 of its declaration's source, in hex (spec §7.8).
  final String sourceHash;

  /// The Lean module that models [library], e.g. `Models.Discount`.
  String get module => modelModule(library);

  /// The Lean constant that models it, e.g. `Models.Discount.applyDiscount`.
  String get lean => '$module.${leanIdent(name)}';

  /// Its Lean type, e.g. `Int64 → Int64 → Int64`.
  String get leanType =>
      [for (final t in parameters) t.lean, returns.lean].join(' → ');

  /// Whether [other] is the same function.
  bool sameAs(ModelFunction other) =>
      other.name == name && other.library == library;
}

/// A binary operator of the law subset.
enum BinaryOp {
  add('+'),
  subtract('-'),
  multiply('*'),
  divide('~/'),
  modulo('%'),
  less('<'),
  lessOrEqual('<='),
  greater('>'),
  greaterOrEqual('>='),
  equal('=='),
  notEqual('!='),
  and('&&'),
  or('||');

  const BinaryOp(this.dart);

  /// The operator as Dart writes it.
  final String dart;

  /// The operator for [dart], or null when the subset has none.
  static BinaryOp? fromDart(String dart) {
    for (final op in values) {
      if (op.dart == dart) return op;
    }
    return null;
  }
}

/// A unary operator of the law subset.
enum UnaryOp {
  negate('-'),
  not('!');

  const UnaryOp(this.dart);

  final String dart;
}

/// An expression of the law subset, with its [type].
sealed class LawExpr {
  const LawExpr();

  LawType get type;
}

/// An `int` literal.
final class IntLiteral extends LawExpr {
  const IntLiteral(this.value);

  /// Its value. The VM's literals fit in 64 bits, except `9223372036854775808`
  /// under unary minus, which the parser folds into the smallest `int`.
  final int value;

  @override
  LawType get type => const IntType();
}

/// A `bool` literal.
final class BoolLiteral extends LawExpr {
  const BoolLiteral(this.value);

  final bool value;

  @override
  LawType get type => const BoolType();
}

/// A law parameter or a local, by name.
final class Reference extends LawExpr {
  const Reference(this.name, this.type);

  final String name;

  @override
  final LawType type;
}

/// An enum constant, `E.v`.
final class EnumValue extends LawExpr {
  const EnumValue(this.type, this.value);

  @override
  final EnumType type;

  /// The value's name.
  final String value;
}

/// `left op right`.
final class Binary extends LawExpr {
  const Binary(this.op, this.left, this.right);

  final BinaryOp op;
  final LawExpr left;
  final LawExpr right;

  @override
  LawType get type => switch (op) {
    BinaryOp.add ||
    BinaryOp.subtract ||
    BinaryOp.multiply ||
    BinaryOp.divide ||
    BinaryOp.modulo => const IntType(),
    _ => const BoolType(),
  };
}

/// `op operand`.
final class Unary extends LawExpr {
  const Unary(this.op, this.operand);

  final UnaryOp op;
  final LawExpr operand;

  @override
  LawType get type => operand.type;
}

/// `condition ? then : otherwise`.
final class Conditional extends LawExpr {
  const Conditional(this.condition, this.then, this.otherwise);

  final LawExpr condition;
  final LawExpr then;
  final LawExpr otherwise;

  @override
  LawType get type => then.type;
}

/// A call to a model function.
final class Call extends LawExpr {
  const Call(this.function, this.arguments);

  final ModelFunction function;
  final List<LawExpr> arguments;

  @override
  LawType get type => function.returns;
}

/// An expression with the Dart source it came from, kept for the
/// translation check (spec §7.6).
final class Sourced<T> {
  const Sourced(this.value, this.source);

  final T value;

  /// The Dart source text, exactly as written.
  final String source;
}

/// A `final` local of a law's body.
final class LawLocal {
  const LawLocal(this.name, this.expr, this.source);

  final String name;
  final LawExpr expr;

  /// The whole declaration statement's source, e.g. `final total = a + b;`.
  final String source;

  LawType get type => expr.type;
}

/// A law's parameter, and the generator that draws it.
final class LawParameter {
  const LawParameter({
    required this.name,
    required this.type,
    required this.generatorSource,
    required this.generatorPortable,
  });

  final String name;
  final LawType type;

  /// The source of the generator argument, e.g. `integers(min: 0)`.
  final String generatorSource;

  /// Whether [generatorSource] names nothing declared in the test file, so
  /// it compiles in another file with the test file's imports (spec §7.1).
  final bool generatorPortable;
}

/// An import directive of a law's test file.
final class LawImport {
  const LawImport(this.uri, this.rest);

  /// The URI as written, e.g. `package:cart/discount.dart` or
  /// `../helpers.dart`.
  final String uri;

  /// What follows the URI up to the `;`, e.g. ` as d show applyDiscount`, or
  /// the empty string.
  final String rest;
}

/// A law the translator can translate (spec §7.1).
final class Law {
  const Law({
    required this.id,
    required this.name,
    required this.file,
    required this.line,
    required this.parameters,
    required this.assumptions,
    required this.locals,
    required this.result,
    required this.models,
    required this.lawHash,
    required this.imports,
  });

  /// Its id, from [name] (spec §7.1), e.g. `discount_never_raises`.
  final String id;

  /// Its full name: the enclosing groups' descriptions and its own.
  final String name;

  /// The test file, relative to the package root, with `/` separators.
  final String file;

  /// The line of the `lawN(` call.
  final int line;

  final List<LawParameter> parameters;

  /// The `assume` conditions, in order.
  final List<Sourced<LawExpr>> assumptions;

  final List<LawLocal> locals;

  /// The returned condition.
  final Sourced<LawExpr> result;

  /// The model functions it calls, in order of first call (spec §7.1).
  final List<ModelFunction> models;

  /// SHA-256 of the `lawN(…)` call's source, in hex.
  final String lawHash;

  /// The test file's imports, for the translation check.
  final List<LawImport> imports;

  /// The Lean module of its proof, e.g. `Proofs.DiscountNeverRaises`.
  String get proofModule => 'Proofs.${upperCamel(id)}';

  /// The theorem the agent proves, e.g. `Proofs.discount_never_raises`.
  String get proofTheorem => 'Proofs.$id';

  /// The theorem the translator generates, e.g.
  /// `Theorems.discount_never_raises`.
  String get theorem => 'Theorems.$id';

  String get statement => 'Statement.$id';
  String get assume => 'Assume.$id';
  String get check => 'Check.$id';

  /// Every enum its parameters, locals and models use.
  Iterable<EnumType> get enums sync* {
    for (final p in parameters) {
      if (p.type case final EnumType e) yield e;
    }
    for (final m in models) {
      for (final t in [...m.parameters, m.returns]) {
        if (t case final EnumType e) yield e;
      }
    }
    for (final local in locals) {
      if (local.type case final EnumType e) yield e;
    }
  }
}

/// Why a law, or a part of one, can't be translated (spec §7.1).
final class Unsupported {
  const Unsupported({
    required this.file,
    required this.line,
    required this.column,
    required this.construct,
    required this.message,
    this.law,
  });

  /// The test file, relative to the package root.
  final String file;
  final int line;
  final int column;

  /// The construct, as short Dart-flavoured text, e.g. `.abs()`.
  final String construct;

  /// What's wrong and, when there is one, what's supported instead.
  final String message;

  /// The law's full name, or null when the problem isn't in one law (a
  /// group with a computed description).
  final String? law;

  @override
  String toString() => '$file:$line:$column: $message';

  Map<String, Object?> toJson() => {
    'law': law,
    'file': file,
    'line': line,
    'column': column,
    'construct': construct,
    'message': message,
  };
}

/// What the parser found in one test file.
final class ParsedLaws {
  const ParsedLaws(this.file, this.laws, this.unsupported);

  /// The test file, relative to the package root.
  final String file;

  /// The laws it can translate, in source order.
  final List<Law> laws;

  /// The problems with the rest, in source order.
  final List<Unsupported> unsupported;
}
