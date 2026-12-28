/// Edits a law's Dart source once a person approves an assumption
/// (spec §7.7).
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

/// [source] with `assume(<condition>);` added to the law whose `lawN(` call
/// is on [line] (1-based): after its last `assume` line, or first in its
/// body. An expression body (`=> c`) becomes a block (`{ assume(…); return
/// c; }`). Returns null when no law is on that line.
///
/// The result isn't formatted: run `dart format` on the file afterwards.
String? addAssumption(
  String source, {
  required int line,
  required String condition,
}) {
  final result = parseString(content: source, throwIfDiagnostics: false);
  final finder = _LawAt(line, result.lineInfo);
  result.unit.accept(finder);
  final body = finder.body;
  if (body == null) return null;
  final statement = 'assume($condition);';
  switch (body) {
    case BlockFunctionBody(:final block):
      final assumes = block.statements.takeWhile(_isAssume).toList();
      final at = assumes.isEmpty ? block.leftBracket.end : assumes.last.end;
      return '${source.substring(0, at)}\n$statement${source.substring(at)}';
    case ExpressionFunctionBody(:final expression):
      return '${source.substring(0, body.offset)}{\n$statement\n'
          'return ${expression.toSource()};\n}${source.substring(body.end)}';
    default:
      return null;
  }
}

bool _isAssume(Statement statement) =>
    statement is ExpressionStatement &&
    statement.expression is MethodInvocation &&
    (statement.expression as MethodInvocation).methodName.name == 'assume';

/// Finds the body of the law called on one line.
class _LawAt extends RecursiveAstVisitor<void> {
  _LawAt(this.line, this.lines);

  final int line;
  final LineInfo lines;
  FunctionBody? body;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (body == null &&
        RegExp(r'^law[1-4]$').hasMatch(node.methodName.name) &&
        lines.getLocation(node.offset).lineNumber == line) {
      final function = node.argumentList.arguments
          .whereType<FunctionExpression>()
          .lastOrNull;
      body = function?.body;
    }
    super.visitMethodInvocation(node);
  }
}
