/// The fixed law translator (spec §7.3): laws in, Lean statements out.
///
/// The agent never writes or edits what this produces. The gate checks the
/// generated files are byte-identical to a fresh translation (spec §7.4).
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'law.dart';
import 'names.dart';
import 'project.dart';

/// One law, translated.
final class TranslatedLaw {
  const TranslatedLaw(this.law, this.text);

  final Law law;

  /// Its `Assume`, `Check` and `Statement` definitions, as they appear in
  /// `Generated/Statements.lean`.
  final String text;

  /// SHA-256 of [text], in hex: the lock's `statementHash` (spec §7.8).
  String get statementHash => sha256.convert(utf8.encode(text)).toString();
}

/// What [translate] produces.
final class Translation {
  const Translation({
    required this.laws,
    required this.files,
    required this.rejected,
  });

  /// The laws it translated, in the order given.
  final List<TranslatedLaw> laws;

  /// The generated files, by path relative to `proofs/`:
  /// `Generated/Types.lean`, `Generated/Statements.lean` and
  /// `Generated/Theorems.lean`.
  final Map<String, String> files;

  /// The laws it left out, and why: a law whose id another law already has,
  /// or that names two enums or two model functions the same way.
  final Map<Law, Unsupported> rejected;
}

/// Translates [laws] (spec §7.3).
///
/// Laws are translated in the order given. A law that clashes with an
/// earlier one (same id, or an enum with the same name from another library)
/// or calls two model functions with the same name is left out, with a
/// problem, so the rest still translate.
Translation translate(List<Law> laws) {
  final accepted = <Law>[];
  final rejected = <Law, Unsupported>{};
  final ids = <String, Law>{};
  final enums = <String, EnumType>{};
  for (final law in laws) {
    final problem = _clash(law, ids, enums);
    if (problem != null) {
      rejected[law] = problem;
      continue;
    }
    ids[law.id] = law;
    for (final e in law.enums) {
      enums[e.name] = e;
    }
    accepted.add(law);
  }
  final translated = [
    for (final law in accepted) TranslatedLaw(law, _lawText(law)),
  ];
  return Translation(
    laws: translated,
    files: {
      'Generated/Types.lean': _types(enums.values),
      'Generated/Statements.lean': _statements(translated),
      'Generated/Theorems.lean': _theorems(accepted),
    },
    rejected: rejected,
  );
}

Unsupported? _clash(
  Law law,
  Map<String, Law> ids,
  Map<String, EnumType> enums,
) {
  Unsupported problem(String construct, String message) => Unsupported(
    file: law.file,
    line: law.line,
    column: 1,
    construct: construct,
    message: message,
    law: law.name,
  );

  if (ids[law.id] case final other?) {
    return problem(
      law.id,
      'The law "${law.name}" has the id `${law.id}`, like "${other.name}" in '
      '${other.file}:${other.line}. Rename one of them so their names differ '
      'in more than case and punctuation.',
    );
  }
  for (final e in law.enums) {
    final known = enums[e.name];
    if (known != null && known != e) {
      return problem(
        e.name,
        'The law uses the enum ${e.name} from ${e.library}, and another law '
        'uses a different ${e.name}, from ${known.library}. Prove them in '
        'separate runs of deputy prove, or rename one enum.',
      );
    }
  }
  final models = <String, ModelFunction>{};
  for (final m in law.models) {
    final known = models[m.name];
    if (known != null && !known.sameAs(m)) {
      return problem(
        m.name,
        'The law calls two functions named ${m.name}, from ${known.library} '
        'and ${m.library}. A law may call only one function by each name.',
      );
    }
    models[m.name] = m;
  }
  return null;
}

String _types(Iterable<EnumType> enums) {
  final out = StringBuffer('$generatedHeader\n');
  final sorted = enums.toList()..sort((a, b) => a.name.compareTo(b.name));
  for (final e in sorted) {
    out
      ..writeln()
      ..writeln('/-- `${e.name}` from ${e.library}. -/')
      ..writeln('inductive ${e.lean} where');
    for (final value in e.values) {
      out.writeln('  | ${leanIdent(value)}');
    }
    out.writeln('  deriving DecidableEq, Repr');
  }
  return out.toString();
}

String _statements(List<TranslatedLaw> laws) {
  final out = StringBuffer()
    ..writeln(generatedHeader)
    ..writeln('import Sheriff.Prelude')
    ..writeln('import Generated.Types')
    ..writeln()
    // Assume.<id> takes every model function, used or not.
    ..writeln('set_option linter.unusedVariables false');
  for (final translated in laws) {
    out
      ..writeln()
      ..write(translated.text);
  }
  return out.toString();
}

String _theorems(List<Law> laws) {
  final imports = {
    'Generated.Statements',
    for (final law in laws) ...law.models.map((m) => m.module),
    for (final law in laws) law.proofModule,
  };
  final out = StringBuffer('$generatedHeader\n');
  for (final module in imports) {
    out.writeln('import $module');
  }
  for (final law in laws) {
    out
      ..writeln()
      ..writeln('/-- ${_docText(law.name)} -/')
      ..writeln('theorem ${_qualified('Theorems', law.id)} :')
      ..writeln(
        '    ${_applied(_qualified('Statement', law.id), law.models.map((m) => m.lean))} :=',
      )
      ..writeln('  ${_qualified('Proofs', law.id)}');
  }
  return out.toString();
}

/// The `Assume`, `Check` and `Statement` definitions of [law].
String _lawText(Law law) {
  final models = [
    for (final m in law.models) '(${leanIdent(m.name)} : ${m.leanType})',
  ];
  final parameters = [
    for (final p in law.parameters) '(${leanIdent(p.name)} : ${p.type.lean})',
  ];
  final arguments = [
    ...law.models.map((m) => leanIdent(m.name)),
    ...law.parameters.map((p) => leanIdent(p.name)),
  ];
  final binders = [...models, ...parameters].join(' ');
  final assumptions = law.assumptions.isEmpty
      ? 'true'
      : law.assumptions.map((a) => _expr(a.value)).join(' &&\n  ');
  final body = [
    for (final local in law.locals)
      'let ${leanIdent(local.name)} := ${_expr(local.expr)}',
    _expr(law.result.value),
  ].join('\n  ');
  final location = '${law.file}:${law.line}';
  return '''
/-- The `assume` lines of "${_docText(law.name)}" ($location). -/
def ${_qualified('Assume', law.id)} $binders : Bool :=
  $assumptions

/-- The returned condition of "${_docText(law.name)}" ($location). -/
def ${_qualified('Check', law.id)} $binders : Bool :=
  $body

/-- "${_docText(law.name)}" ($location): for every input that passes its
`assume` lines, it returns `true`. -/
def ${[_qualified('Statement', law.id), ...models].join(' ')} : Prop :=
  ∀ ${parameters.join(' ')},
    ${_applied(_qualified('Assume', law.id), arguments)} = true →
    ${_applied(_qualified('Check', law.id), arguments)} = true
''';
}

/// [e] as a Lean `Bool` or `Int64` term (spec §7.3): an atom, or wrapped in
/// parentheses, so it can go anywhere an argument can.
String _expr(LawExpr e) => switch (e) {
  IntLiteral(:final value) => '($value : Int64)',
  BoolLiteral(:final value) => '$value',
  Reference(:final name) => leanIdent(name),
  EnumValue(:final type, :final value) => type.leanValue(value),
  Unary(op: UnaryOp.negate, :final operand) => '(-${_expr(operand)})',
  Unary(op: UnaryOp.not, :final operand) => '(!${_expr(operand)})',
  Conditional(:final condition, :final then, :final otherwise) =>
    '(if ${_expr(condition)} then ${_expr(then)} else ${_expr(otherwise)})',
  Call(:final function, :final arguments) => _applied(
    leanIdent(function.name),
    arguments.map(_expr),
    parenthesize: true,
  ),
  Binary(:final op, :final left, :final right) => _binary(
    op,
    _expr(left),
    _expr(right),
  ),
};

String _binary(BinaryOp op, String a, String b) => switch (op) {
  BinaryOp.add => '($a + $b)',
  BinaryOp.subtract => '($a - $b)',
  BinaryOp.multiply => '($a * $b)',
  BinaryOp.divide => '(Sheriff.dartDiv $a $b)',
  BinaryOp.modulo => '(Sheriff.dartMod $a $b)',
  BinaryOp.less => '(decide ($a < $b))',
  BinaryOp.lessOrEqual => '(decide ($a ≤ $b))',
  BinaryOp.greater => '(decide ($a > $b))',
  BinaryOp.greaterOrEqual => '(decide ($a ≥ $b))',
  BinaryOp.equal => '(decide ($a = $b))',
  BinaryOp.notEqual => '(!decide ($a = $b))',
  BinaryOp.and => '($a && $b)',
  BinaryOp.or => '($a || $b)',
};

/// [function] applied to [arguments], e.g. `f a b`, or just `f` with none.
String _applied(
  String function,
  Iterable<String> arguments, {
  bool parenthesize = false,
}) {
  if (arguments.isEmpty) return function;
  final applied = [function, ...arguments].join(' ');
  return parenthesize ? '($applied)' : applied;
}

/// `namespace.id`, with the id in `«»` when Lean needs it.
String _qualified(String namespace, String id) => '$namespace.${leanIdent(id)}';

/// [text] made safe inside a Lean doc comment, which ends at `-/`.
String _docText(String text) => text.replaceAll('-/', '- /');
