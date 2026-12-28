/// What the prove agent proposes instead of a proof (spec §7.7): an extra
/// `assume` line, or a counterexample. Neither counts on the agent's word.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

/// One proposal about a law.
sealed class Proposal {
  const Proposal(this.law, this.reason);

  /// The law's id.
  final String law;

  /// Why the agent proposes it.
  final String reason;

  Map<String, Object?> toJson();
}

/// Add `assume(<condition>);` to the law. Only a person approves it.
final class AssumptionProposal extends Proposal {
  const AssumptionProposal(super.law, super.reason, this.condition);

  /// A Dart condition over the law's parameters, e.g. `subtotal >= 0`.
  final String condition;

  /// The line a person adds to the law.
  String get line => 'assume($condition);';

  @override
  Map<String, Object?> toJson() => {
    'law': law,
    'kind': 'assume',
    'condition': condition,
    'reason': reason,
  };
}

/// The law is false: these values break it. sheriff replays them against
/// the Dart law before anyone believes it.
final class CounterexampleProposal extends Proposal {
  const CounterexampleProposal(super.law, super.reason, this.values);

  /// The input, by parameter name, each value as the model server writes it.
  final Map<String, String> values;

  @override
  Map<String, Object?> toJson() => {
    'law': law,
    'kind': 'counterexample',
    'values': values,
    'reason': reason,
  };
}

/// The proposals in the file at [path], and a problem for each entry that
/// isn't one. A missing file has none.
({List<Proposal> proposals, List<String> problems}) readProposals(String path) {
  final file = File(path);
  if (!file.existsSync()) return (proposals: const [], problems: const []);
  final Object? json;
  try {
    json = jsonDecode(file.readAsStringSync());
  } on FormatException catch (e) {
    return (
      proposals: const [],
      problems: ['The proposals file isn\'t JSON: ${e.message}.'],
    );
  }
  final entries = json is Map ? json['proposals'] : null;
  if (entries is! List) {
    return (
      proposals: const [],
      problems: ['The proposals file has no "proposals" list.'],
    );
  }
  final proposals = <Proposal>[];
  final problems = <String>[];
  for (final (i, entry) in entries.indexed) {
    final proposal = _proposal(entry);
    switch (proposal) {
      case final Proposal p:
        proposals.add(p);
      case final String problem:
        problems.add('Proposal ${i + 1}: $problem');
    }
  }
  return (proposals: proposals, problems: problems);
}

/// A [Proposal], or why [entry] isn't one.
Object _proposal(Object? entry) {
  if (entry is! Map) return 'it isn\'t an object.';
  final law = entry['law'];
  final reason = entry['reason'];
  if (law is! String || reason is! String) {
    return 'it needs "law" (the law\'s id) and "reason" as strings.';
  }
  switch (entry['kind']) {
    case 'assume':
      final condition = entry['condition'];
      if (condition is! String || !isOneExpression(condition)) {
        return '"condition" must be one Dart expression, such as '
            '"subtotal >= 0".';
      }
      return AssumptionProposal(law, reason, condition.trim());
    case 'counterexample':
      final values = entry['values'];
      if (values is! Map || values.values.any((v) => v is! String)) {
        return '"values" must map each parameter to a string, such as '
            '{"subtotal": "-9223372036854775808"}.';
      }
      return CounterexampleProposal(law, reason, values.cast());
    default:
      return '"kind" must be "assume" or "counterexample".';
  }
}

/// Whether [text] is exactly one Dart expression, so inserting it as
/// `assume(<text>);` can't add another statement.
bool isOneExpression(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.contains('\n')) return false;
  const before = 'final _ = ';
  final result = parseString(
    content: '$before$trimmed;',
    throwIfDiagnostics: false,
  );
  if (result.errors.isNotEmpty) return false;
  final declarations = result.unit.declarations;
  if (declarations.length != 1) return false;
  final declaration = declarations.single;
  if (declaration is! TopLevelVariableDeclaration) return false;
  final variables = declaration.variables.variables;
  if (variables.length != 1) return false;
  final initializer = variables.single.initializer;
  return initializer != null &&
      initializer.offset == before.length &&
      initializer.end == before.length + trimmed.length;
}
