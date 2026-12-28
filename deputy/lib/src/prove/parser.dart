/// Reads the laws in test files into the IR of `law.dart` (spec §7.1).
library;

import 'dart:convert';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../errors.dart';
import 'law.dart';
import 'names.dart';

/// Finds the `law1`–`law4` calls in test files and reads each into a [Law],
/// or into the [Unsupported] diagnostics that say why it can't be
/// translated (spec §7.1).
class LawParser {
  LawParser(this.packageRoot, {this.sdkPath});

  /// The absolute package root. Paths in the results are relative to it.
  final String packageRoot;

  /// The Dart SDK to read the `dart:` libraries from, or null for the
  /// analyzer's default: the SDK of the running executable.
  final String? sdkPath;

  /// Parses [files], absolute paths of test files in the package, in the
  /// order given. Law ids and enum names must be unique across all of them.
  ///
  /// Throws `target.syntax_error` when a file doesn't parse. [tool] is the
  /// command (`dart` or `flutter`) its hint names.
  Future<List<ParsedLaws>> parse(
    List<String> files, {
    String tool = 'dart',
  }) async {
    final collection = AnalysisContextCollection(
      includedPaths: files,
      sdkPath: sdkPath,
    );
    try {
      final run = _Run(p.join(packageRoot, 'lib'));
      final results = <ParsedLaws>[];
      for (final file in files) {
        final session = collection.contextFor(file).currentSession;
        final result = await session.getResolvedUnit(file);
        if (result is! ResolvedUnitResult) {
          throw StateError('The analyzer could not resolve $file: $result');
        }
        final relative = _relative(file);
        _throwOnSyntaxError(result, relative, tool);
        final parser = _FileParser(run, result, relative);
        result.unit.accept(_LawFinder(parser));
        results.add(
          ParsedLaws(
            relative,
            List.unmodifiable(parser.laws),
            List.unmodifiable(parser.unsupported),
          ),
        );
      }
      return results;
    } finally {
      await collection.dispose();
    }
  }

  String _relative(String file) =>
      p.posix.joinAll(p.split(p.relative(file, from: packageRoot)));

  static void _throwOnSyntaxError(
    ResolvedUnitResult result,
    String path,
    String tool,
  ) {
    final errors = result.diagnostics
        .where((d) => d.diagnosticCode.type == DiagnosticType.SYNTACTIC_ERROR)
        .toList();
    if (errors.isEmpty) return;
    final first = errors.first;
    final location = result.lineInfo.getLocation(first.offset);
    final message = first.message.endsWith('.')
        ? first.message
        : '${first.message}.';
    final more = errors.length == 1
        ? ''
        : ' ${errors.length - 1} more syntax '
              'error${errors.length == 2 ? '' : 's'} in it.';
    throw DeputyException(
      ErrorCode.targetSyntaxError,
      '$path doesn\'t parse. Line ${location.lineNumber}, column '
      '${location.columnNumber}: $message$more',
      hint:
          'Fix the syntax, then run deputy prove again. `$tool analyze '
          '$path` lists every error.',
    );
  }
}

/// What one [LawParser.parse] call shares across its files: the ids and
/// enum names taken so far, and the model functions read so far.
class _Run {
  _Run(this.libDirectory);

  /// The package's `lib/`, absolute.
  final String libDirectory;

  /// Each law id taken, with where its law is.
  final ids = <String, String>{};

  /// Each enum name taken, with its type.
  final enums = <String, EnumType>{};

  /// Model functions read so far, by element. `null` marks a function that
  /// isn't one, so it's checked only once.
  final functions = <Element, ModelFunction?>{};

  /// Why each function in [functions] that isn't a model function isn't.
  final functionProblems = <Element, String>{};

  /// Whether [element] is declared in the package's `lib/`.
  bool inLib(Element element) {
    final path = sourcePath(element);
    return path != null && p.isWithin(libDirectory, path);
  }

  /// The package-relative path of a library in `lib/`, e.g.
  /// `lib/discount.dart`.
  String libraryPath(Element element) => p.posix.joinAll([
    'lib',
    ...p.split(p.relative(sourcePath(element)!, from: libDirectory)),
  ]);
}

/// The absolute path of the file that declares [element], or null for an
/// element with no file.
String? sourcePath(Element element) =>
    element.firstFragment.libraryFragment?.source.fullName;

/// Whether [element] is declared by a library of [package].
bool _fromPackage(Element? element, Set<String> packages) {
  final uri = element?.library?.uri;
  return uri != null &&
      uri.scheme == 'package' &&
      uri.pathSegments.isNotEmpty &&
      packages.contains(uri.pathSegments.first);
}

const _sheriff = {'sheriff'};
const _testPackages = {'test', 'test_api', 'test_core', 'flutter_test'};

/// The arity of a call to sheriff's `law1`–`law4`, or null when [node] isn't
/// one.
int? _lawArity(MethodInvocation node) {
  if (node.target != null && node.target is! SimpleIdentifier) return null;
  final match = RegExp(r'^law([1-4])$').firstMatch(node.methodName.name);
  if (match == null) return null;
  final element = node.methodName.element;
  if (element is! TopLevelFunctionElement || !_fromPackage(element, _sheriff)) {
    return null;
  }
  return int.parse(match.group(1)!);
}

/// Whether [node] is a call to sheriff's top-level `assume`.
bool _isAssume(Expression node) {
  if (node is! MethodInvocation || node.methodName.name != 'assume') {
    return false;
  }
  final element = node.methodName.element;
  return element is TopLevelFunctionElement && _fromPackage(element, _sheriff);
}

/// Whether [node] is a call to `package:test`'s `group`.
bool _isGroup(MethodInvocation node) =>
    node.methodName.name == 'group' &&
    _fromPackage(node.methodName.element, _testPackages);

/// SHA-256 of [text], in hex.
String _sha256(String text) => sha256.convert(utf8.encode(text)).toString();

/// Visits a test file and hands each law call to [parser].
class _LawFinder extends RecursiveAstVisitor<void> {
  _LawFinder(this.parser);

  final _FileParser parser;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final arity = _lawArity(node);
    if (arity == null) {
      super.visitMethodInvocation(node);
    } else {
      parser.law(node, arity);
    }
  }
}

/// Reads the laws of one file.
class _FileParser {
  _FileParser(this.run, this.result, this.file);

  final _Run run;
  final ResolvedUnitResult result;

  /// The file, relative to the package root.
  final String file;

  final laws = <Law>[];
  final unsupported = <Unsupported>[];

  /// The groups already reported for a computed description, by offset.
  final _reportedGroups = <int>{};

  late final List<LawImport> imports = [
    for (final directive in result.unit.directives.whereType<ImportDirective>())
      LawImport(
        directive.uri.stringValue ?? directive.uri.toSource(),
        _text(directive.uri.end, directive.semicolon.offset),
      ),
  ];

  String get _content => result.content;
  LineInfo get _lines => result.lineInfo;

  String _text(int start, int end) => _content.substring(start, end);
  String _source(AstNode node) => _text(node.offset, node.end);

  /// Reads the law call [node], which takes [arity] inputs.
  void law(MethodInvocation node, int arity) {
    final groups = _groups(node);
    if (groups == null) return;
    final positional = node.argumentList.arguments
        .whereType<Expression>()
        .toList();
    if (positional.length != arity + 2) return; // A compile error.

    final description = positional.first;
    final own = description is StringLiteral ? description.stringValue : null;
    if (own == null) {
      unsupported.add(
        _unsupported(
          description,
          construct: 'description',
          message:
              'The law\'s description isn\'t a plain string: '
              '`${_snippet(description)}`. Write it as a string literal with '
              'no interpolation, so the law has a fixed name and id.',
        ),
      );
      return;
    }
    final name = [...groups, own].join(' ');
    _LawReader(
      this,
      node,
      name,
      positional.sublist(1, arity + 1),
      positional.last,
    ).read();
  }

  /// The descriptions of the groups around [node], outermost first, or null
  /// when one of them isn't a plain string (reported once per group).
  List<String>? _groups(AstNode node) {
    final names = <String>[];
    for (AstNode? at = node.parent; at != null; at = at.parent) {
      if (at is! MethodInvocation || !_isGroup(at)) continue;
      final arguments = at.argumentList.arguments.whereType<Expression>();
      if (arguments.isEmpty) continue;
      final description = arguments.first;
      final name = description is StringLiteral
          ? description.stringValue
          : null;
      if (name == null) {
        if (_reportedGroups.add(at.offset)) {
          unsupported.add(
            _unsupported(
              description,
              construct: 'group',
              message:
                  'The group\'s description isn\'t a plain string: '
                  '`${_snippet(description)}`, so the laws in it have no '
                  'fixed name. Write it as a string literal with no '
                  'interpolation.',
            ),
          );
        }
        return null;
      }
      names.insert(0, name);
    }
    return names;
  }

  Unsupported _unsupported(
    AstNode node, {
    required String construct,
    required String message,
    String? law,
  }) {
    final location = _lines.getLocation(node.offset);
    return Unsupported(
      file: file,
      line: location.lineNumber,
      column: location.columnNumber,
      construct: construct,
      message: message,
      law: law,
    );
  }

  int lineOf(AstNode node) => _lines.getLocation(node.offset).lineNumber;
}

/// The parts of the law subset, for messages.
const _subset =
    'A law may use int and bool literals, its parameters, final locals, enum '
    'constants, + - * ~/ % and unary -, < <= > >=, == !=, && || !, ?: and '
    'calls to top-level functions declared in lib/.';

/// Reads one law call into a [Law] or diagnostics.
class _LawReader {
  _LawReader(this.file, this.call, this.name, this.generators, this.body);

  final _FileParser file;
  final MethodInvocation call;
  final String name;
  final List<Expression> generators;
  final Expression body;

  final _problems = <Unsupported>[];

  /// The parameters and locals an expression may name. A local that isn't
  /// in the subset maps to null: names of it report nothing more, since its
  /// own diagnostic covers them.
  final _scope = <Element, Reference?>{};
  final _models = <ModelFunction>[];

  _Run get run => file.run;

  void _problem(AstNode node, String construct, String message) =>
      _problems.add(
        file._unsupported(
          node,
          construct: construct,
          message: message,
          law: name,
        ),
      );

  void read() {
    final function = body;
    if (function is! FunctionExpression) {
      _problem(
        body,
        _snippet(body),
        'The law\'s body is `${_snippet(body)}`, not a function literal. '
        'Write the body in the law call: `(n) { assume(…); final … = …; '
        'return …; }` or `(n) => …`.',
      );
      return _finish(null);
    }
    final parameters = _parameters(function);
    final functionBody = function.body;
    if (functionBody.isAsynchronous || functionBody.isGenerator) {
      _problem(
        functionBody,
        functionBody.keyword?.lexeme ?? 'async',
        'The law\'s body is `${functionBody.keyword?.lexeme}`. A law\'s '
        'body is synchronous and returns a bool.',
      );
      return _finish(null);
    }
    final parts = switch (functionBody) {
      ExpressionFunctionBody(:final expression) => _expressionBody(expression),
      BlockFunctionBody(:final block) => _blockBody(block),
      _ => null,
    };
    if (parameters == null || parts == null) return _finish(null);
    _finish(
      Law(
        id: lawId(name),
        name: name,
        file: file.file,
        line: file.lineOf(call.methodName),
        parameters: parameters,
        assumptions: parts.assumptions,
        locals: parts.locals,
        result: parts.result,
        models: List.unmodifiable(_models),
        lawHash: _sha256(file._source(call)),
        imports: file.imports,
      ),
    );
  }

  /// Adds [law] when it and the run have no problems, or the problems.
  void _finish(Law? law) {
    if (law != null && _problems.isEmpty) _checkRun(law);
    if (law != null && _problems.isEmpty) {
      run.ids[law.id] = '${law.file}:${law.line}';
      for (final type in law.enums) {
        run.enums[type.name] = type;
      }
      file.laws.add(law);
    } else {
      file.unsupported.addAll(_problems);
    }
  }

  /// Checks [law] against the rest of the run: ids and enum names must be
  /// unique.
  void _checkRun(Law law) {
    final taken = run.ids[law.id];
    if (taken != null) {
      _problem(
        call.methodName,
        'id ${law.id}',
        'The law\'s id, `${law.id}`, is also the id of the law at $taken. '
            'Ids come from the full name (spec §7.1), so rename one of the laws.',
      );
    }
    for (final type in law.enums.toSet()) {
      final other = run.enums[type.name];
      if (other != null && other != type) {
        _problem(
          call.methodName,
          type.name,
          'The law uses the enum `${type.name}` from ${type.library}, and '
          'another law uses a different `${type.name}` from ${other.library}. '
          'Both would be `${type.lean}` in Lean, so rename one of the enums '
          'or prove these laws in separate runs.',
        );
      }
    }
  }

  List<LawParameter>? _parameters(FunctionExpression function) {
    final declared = function.parameters?.parameters ?? const [];
    if (declared.length != generators.length) return null; // Compile error.
    final parameters = <LawParameter>[];
    var ok = true;
    for (final (i, parameter) in declared.indexed) {
      final element = parameter.declaredFragment?.element;
      final type = element == null ? null : _type(element.type);
      if (element == null || type == null) {
        ok = false;
        if (element != null) _scope[element] = null;
        _problem(
          parameter,
          '${element?.type.getDisplayString() ?? '?'} '
              '${parameter.name?.lexeme}',
          'The parameter `${parameter.name?.lexeme}` is a '
              '`${element?.type.getDisplayString()}`. A law\'s parameters must be '
              'int, bool or an enum declared in lib/ (spec §7.1). The law still '
              'runs as a test.',
        );
        continue;
      }
      final name = parameter.name!.lexeme;
      _scope[element] = Reference(name, type);
      final generator = generators[i];
      parameters.add(
        LawParameter(
          name: name,
          type: type,
          generatorSource: file._source(generator),
          generatorPortable: _portable(generator),
        ),
      );
    }
    return ok ? parameters : null;
  }

  /// Whether [generator] names nothing declared in the test file.
  bool _portable(Expression generator) {
    final visitor = _DeclaredIn(file.result.path);
    generator.accept(visitor);
    return !visitor.found;
  }

  ({
    List<Sourced<LawExpr>> assumptions,
    List<LawLocal> locals,
    Sourced<LawExpr> result,
  })?
  _expressionBody(Expression expression) {
    final result = _condition(expression);
    if (result == null) return null;
    return (assumptions: const [], locals: const [], result: result);
  }

  ({
    List<Sourced<LawExpr>> assumptions,
    List<LawLocal> locals,
    Sourced<LawExpr> result,
  })?
  _blockBody(Block block) {
    final assumptions = <Sourced<LawExpr>>[];
    final locals = <LawLocal>[];
    Sourced<LawExpr>? result;
    var ok = true;
    var seenLocal = false;
    var seenReturn = false;
    for (final statement in block.statements) {
      if (seenReturn) {
        ok = false;
        _problem(
          statement,
          _snippet(statement),
          'Nothing may follow a law\'s `return`.',
        );
      } else if (statement is ExpressionStatement &&
          _isAssume(statement.expression)) {
        final call = statement.expression as MethodInvocation;
        if (seenLocal) {
          ok = false;
          _problem(
            statement,
            'assume',
            'This `assume` comes after a local. Put every `assume(…);` line '
                'first, then the final locals, then `return`.',
          );
          continue;
        }
        final condition = call.argumentList.arguments
            .whereType<Expression>()
            .single;
        final sourced = _condition(condition);
        if (sourced == null) {
          ok = false;
        } else {
          assumptions.add(sourced);
        }
      } else if (statement is VariableDeclarationStatement) {
        seenLocal = true;
        final local = _local(statement);
        if (local == null) {
          ok = false;
        } else {
          locals.add(local);
        }
      } else if (statement is ReturnStatement) {
        seenReturn = true;
        final expression = statement.expression;
        if (expression == null) {
          ok = false;
          continue;
        }
        result = _condition(expression);
        if (result == null) ok = false;
      } else {
        ok = false;
        _problem(
          statement,
          _snippet(statement),
          'A law\'s body holds only `assume(…);` lines, then `final` '
          'locals, then `return …;`. Move this logic into a top-level '
          'function in lib/ and call it from the law.',
        );
      }
    }
    if (!seenReturn && ok) {
      ok = false;
      _problem(block, 'no return', 'The law\'s body has no `return`.');
    }
    if (!ok || result == null) return null;
    return (assumptions: assumptions, locals: locals, result: result);
  }

  /// A bool expression with its source, or null when it isn't in the subset.
  Sourced<LawExpr>? _condition(Expression expression) {
    final expr = _expr(expression);
    return expr == null ? null : Sourced(expr, file._source(expression));
  }

  LawLocal? _local(VariableDeclarationStatement statement) {
    final list = statement.variables;
    final variables = list.variables;
    void unbind() {
      for (final v in variables) {
        final element = v.declaredFragment?.element;
        if (element != null) _scope[element] = null;
      }
    }

    if (!list.isFinal || list.lateKeyword != null || variables.length != 1) {
      unbind();
      _problem(
        statement,
        _snippet(statement),
        'A law\'s locals are `final`, one per statement, with a value: '
        '`final x = …;`.',
      );
      return null;
    }
    final variable = variables.single;
    final element = variable.declaredFragment?.element;
    final initializer = variable.initializer;
    if (element == null || initializer == null) {
      unbind();
      _problem(
        statement,
        _snippet(statement),
        'A law\'s locals are `final`, with a value: `final x = …;`.',
      );
      return null;
    }
    final expr = _expr(initializer);
    if (expr == null) {
      unbind();
      return null;
    }
    final annotation = list.type?.type;
    if (annotation != null && _type(annotation) != expr.type) {
      unbind();
      _problem(
        list.type!,
        _snippet(list.type!),
        'The local `${variable.name.lexeme}` is declared as '
        '`${annotation.getDisplayString()}`, which isn\'t its value\'s type '
        'in the subset (${expr.type}).',
      );
      return null;
    }
    final name = variable.name.lexeme;
    _scope[element] = Reference(name, expr.type);
    return LawLocal(name, expr, file._source(statement));
  }

  /// [type] in the subset, or null when it isn't one.
  LawType? _type(DartType type) {
    if (type.nullabilitySuffix != NullabilitySuffix.none) return null;
    if (type.isDartCoreInt) return const IntType();
    if (type.isDartCoreBool) return const BoolType();
    if (type is InterfaceType && type.element is EnumElement) {
      final element = type.element as EnumElement;
      if (!run.inLib(element)) return null;
      return EnumType(element.name ?? '', [
        for (final c in element.constants) c.name ?? '',
      ], library: run.libraryPath(element));
    }
    return null;
  }

  /// [expression] in the subset, or null after reporting why it isn't.
  ///
  /// A part that fails is reported once: the expressions around it don't
  /// report type problems that follow from it.
  LawExpr? _expr(Expression expression) {
    switch (expression) {
      case ParenthesizedExpression(:final expression):
        return _expr(expression);
      case IntegerLiteral():
        return _intLiteral(expression, negate: false);
      case BooleanLiteral(:final value):
        return BoolLiteral(value);
      case SimpleIdentifier():
        return _identifier(expression);
      case PrefixedIdentifier():
        return _enumConstant(expression, expression.identifier) ??
            _notInSubset(expression);
      case PropertyAccess():
        return _enumConstant(expression, expression.propertyName) ??
            _notInSubset(expression);
      case BinaryExpression():
        return _binary(expression);
      case PrefixExpression():
        return _prefix(expression);
      case ConditionalExpression():
        return _conditional(expression);
      case MethodInvocation():
        return _call(expression);
      default:
        return _notInSubset(expression);
    }
  }

  LawExpr? _intLiteral(IntegerLiteral literal, {required bool negate}) {
    final value = literal.value;
    if (value != null) return IntLiteral(negate ? -value : value);
    // The VM accepts 9223372036854775808 only under unary minus.
    final digits = literal.literal.lexeme.replaceAll('_', '');
    if (negate && BigInt.tryParse(digits) == BigInt.two.pow(63)) {
      return const IntLiteral(-9223372036854775807 - 1);
    }
    _problem(
      literal,
      literal.literal.lexeme,
      'The literal `${literal.literal.lexeme}` doesn\'t fit in a 64-bit int.',
    );
    return null;
  }

  LawExpr? _identifier(SimpleIdentifier identifier) {
    final element = identifier.element;
    if (element != null && _scope.containsKey(element)) return _scope[element];
    final what = switch (element) {
      TopLevelVariableElement() ||
      GetterElement() => 'a top-level variable or getter',
      TopLevelFunctionElement() => 'a function value',
      _ => 'a name the law doesn\'t declare',
    };
    _problem(
      identifier,
      identifier.name,
      '`${identifier.name}` is $what, which isn\'t in the law subset. A law '
      'names only its parameters and final locals; pass anything else in '
      'through a top-level function in lib/.',
    );
    return null;
  }

  /// The enum constant [node] names through [name], or null when it doesn't
  /// name one in `lib/`.
  LawExpr? _enumConstant(Expression node, SimpleIdentifier name) {
    var element = name.element;
    if (element is GetterElement) element = element.variable;
    if (element is! FieldElement || !element.isEnumConstant) return null;
    final owner = element.enclosingElement;
    if (owner is! EnumElement) return null;
    final type = _type(owner.thisType);
    if (type is! EnumType) return null;
    return EnumValue(type, element.name ?? '');
  }

  LawExpr? _binary(BinaryExpression node) {
    final lexeme = node.operator.lexeme;
    final op = BinaryOp.fromDart(lexeme);
    final left = _expr(node.leftOperand);
    final right = _expr(node.rightOperand);
    if (op == null) {
      _problem(node, lexeme, switch (lexeme) {
        '/' =>
          'The operator `/` divides to a double, which the law subset '
              'doesn\'t have. Use `~/` for whole-number division.',
        _ => 'The operator `$lexeme` isn\'t in the law subset. $_subset',
      });
      return null;
    }
    if (left == null || right == null) return null;
    final ok = switch (op) {
      BinaryOp.equal || BinaryOp.notEqual => left.type == right.type,
      BinaryOp.and || BinaryOp.or => _isBool(left) && _isBool(right),
      _ => _isInt(left) && _isInt(right),
    };
    if (!ok) {
      _problem(
        node,
        lexeme,
        '`${_snippet(node)}` applies `$lexeme` to ${left.type} and '
        '${right.type}. In the law subset, arithmetic and < <= > >= take '
        'ints, && and || take bools, and == != take two values of one type.',
      );
      return null;
    }
    return Binary(op, left, right);
  }

  LawExpr? _prefix(PrefixExpression node) {
    final lexeme = node.operator.lexeme;
    final operand = node.operand;
    if (lexeme == '-' && operand is IntegerLiteral) {
      return _intLiteral(operand, negate: true);
    }
    final op = switch (lexeme) {
      '-' => UnaryOp.negate,
      '!' => UnaryOp.not,
      _ => null,
    };
    final inner = _expr(operand);
    if (op == null) {
      _problem(
        node,
        lexeme,
        'The operator `$lexeme` isn\'t in the law subset. $_subset',
      );
      return null;
    }
    if (inner == null) return null;
    final ok = op == UnaryOp.negate ? _isInt(inner) : _isBool(inner);
    if (!ok) {
      _problem(
        node,
        lexeme,
        '`$lexeme` applies to ${op == UnaryOp.negate ? 'an int' : 'a bool'}, '
        'not ${inner.type}.',
      );
      return null;
    }
    return Unary(op, inner);
  }

  LawExpr? _conditional(ConditionalExpression node) {
    final condition = _expr(node.condition);
    final then = _expr(node.thenExpression);
    final otherwise = _expr(node.elseExpression);
    if (condition == null || then == null || otherwise == null) return null;
    if (!_isBool(condition) || then.type != otherwise.type) {
      _problem(
        node,
        '?:',
        '`${_snippet(node)}` needs a bool condition and two branches of one '
            'type, but has ${condition.type}, ${then.type} and '
            '${otherwise.type}.',
      );
      return null;
    }
    return Conditional(condition, then, otherwise);
  }

  LawExpr? _call(MethodInvocation node) {
    final target = node.target;
    final element = node.methodName.element?.baseElement;
    final isPrefixed =
        target is SimpleIdentifier && target.element is PrefixElement;
    if (target != null && !isPrefixed) {
      // A method on a value: report it, and what it's called on. A static
      // method's class name needs no report of its own.
      final onType = target is Identifier && target.element is InterfaceElement;
      if (!onType) _expr(target);
      _problem(
        node.methodName,
        '.${node.methodName.name}()',
        '`${_snippet(node)}` calls the method `${node.methodName.name}`, '
            'which isn\'t in the law subset. A law may call only top-level '
            'functions declared in lib/: move the code into one, e.g. '
            '`int ${node.methodName.name}Of(int n)`, and call that.',
      );
      return null;
    }
    if (element is! TopLevelFunctionElement) {
      _problem(
        node,
        '${node.methodName.name}()',
        '`${_snippet(node)}` doesn\'t call a top-level function. $_subset',
      );
      return null;
    }
    final model = _model(element, node);
    if (model != null && !_register(model, node)) return null;
    final arguments = [
      for (final a in node.argumentList.arguments.whereType<Expression>())
        _expr(a),
    ];
    if (model == null || arguments.contains(null)) return null;
    if (arguments.length != model.parameters.length) return null;
    for (final (i, argument) in arguments.indexed) {
      if (argument!.type != model.parameters[i]) return null; // Compile error.
    }
    return Call(model, arguments.cast<LawExpr>());
  }

  /// Adds [model] to the law's model functions, in order of first call.
  /// Returns false after reporting a clash: another function of the same
  /// name, from another library.
  bool _register(ModelFunction model, MethodInvocation at) {
    if (_models.any(model.sameAs)) return true;
    final clash = _models.where((m) => m.name == model.name).firstOrNull;
    if (clash != null) {
      _problem(
        at,
        model.name,
        'The law calls `${model.name}` from ${model.library} and from '
        '${clash.library}. Its Lean statement names each model function by '
        'its Dart name, so give one of them another name.',
      );
      return false;
    }
    _models.add(model);
    return true;
  }

  /// The model function for [element], or null after reporting why it
  /// isn't one.
  ModelFunction? _model(TopLevelFunctionElement element, MethodInvocation at) {
    if (!run.functions.containsKey(element)) {
      final problem = _modelProblem(element);
      if (problem == null) {
        run.functions[element] = _readModel(element);
      } else {
        run.functions[element] = null;
        run.functionProblems[element] = problem;
      }
    }
    final model = run.functions[element];
    if (model == null) {
      _problem(at, '${element.name}()', run.functionProblems[element]!);
    }
    return model;
  }

  /// Why [element] can't be a model function, or null when it can.
  String? _modelProblem(TopLevelFunctionElement element) {
    final name = element.name;
    if (!run.inLib(element)) {
      final library = element.library.uri;
      return '`$name` comes from $library. A law may call only top-level '
          'functions declared in this package\'s lib/: write the logic as '
          'one there, e.g. `int $name(…)`, and call that.';
    }
    if (element.typeParameters.isNotEmpty) {
      return '`$name` is generic. Model functions have fixed types: int, '
          'bool or an enum declared in lib/.';
    }
    if (element.isExternal) {
      return '`$name` is external, so it has no Dart body to model.';
    }
    final optional = element.formalParameters
        .where((p) => !p.isRequiredPositional)
        .map((p) => '`${p.name}`');
    if (optional.isNotEmpty) {
      return '`$name` has optional or named parameters '
          '(${optional.join(', ')}). Model functions take only required '
          'positional parameters.';
    }
    final types = [
      for (final p in element.formalParameters) p.type,
      element.returnType,
    ];
    final outside = types.where((t) => _type(t) == null).toList();
    if (outside.isNotEmpty) {
      return '`$name` takes or returns '
          '${outside.map((t) => '`${t.getDisplayString()}`').join(', ')}. '
          'Model functions take and return only int, bool or an enum '
          'declared in lib/.';
    }
    return null;
  }

  ModelFunction _readModel(TopLevelFunctionElement element) => ModelFunction(
    name: element.name ?? '',
    library: run.libraryPath(element),
    parameters: [for (final p in element.formalParameters) _type(p.type)!],
    returns: _type(element.returnType)!,
    sourceHash: _sha256(_declarationSource(element)),
  );

  /// The source of [element]'s declaration, from its first token after any
  /// doc comment and metadata to its end.
  String _declarationSource(TopLevelFunctionElement element) {
    final path = sourcePath(element)!;
    final unit = element.session!.getParsedUnit(path);
    if (unit is! ParsedUnitResult) {
      throw StateError('The analyzer could not parse $path: $unit');
    }
    final declaration = unit.unit.declarations
        .whereType<FunctionDeclaration>()
        .firstWhere((d) => d.name.lexeme == element.name);
    return unit.content.substring(
      declaration.firstTokenAfterCommentAndMetadata.offset,
      declaration.end,
    );
  }

  LawExpr? _notInSubset(Expression node) {
    final (construct, kind) = _describe(node);
    _problem(
      node,
      construct,
      '`${_snippet(node)}` is $kind, which isn\'t in the law subset. '
      '$_subset',
    );
    return null;
  }

  bool _isInt(LawExpr e) => e.type is IntType;
  bool _isBool(LawExpr e) => e.type is BoolType;
}

/// A short name for [node]'s construct, and how a message describes it.
(String, String) _describe(Expression node) => switch (node) {
  PrefixedIdentifier(:final identifier) ||
  PropertyAccess(
    propertyName: final identifier,
  ) => ('.${identifier.name}', 'a getter or field'),
  StringLiteral() => ('string', 'a string'),
  DoubleLiteral() => ('double', 'a double'),
  NullLiteral() => ('null', 'null'),
  ListLiteral() => ('list literal', 'a list literal'),
  SetOrMapLiteral() => ('set or map literal', 'a set or map literal'),
  RecordLiteral() => ('record', 'a record'),
  IsExpression() => ('is', 'a type test'),
  AsExpression() => ('as', 'a cast'),
  CascadeExpression() => ('..', 'a cascade'),
  InstanceCreationExpression() => ('constructor', 'a constructor call'),
  FunctionExpression() => ('function literal', 'a function literal'),
  FunctionExpressionInvocation() => ('call', 'a call of a function value'),
  IndexExpression() => ('[]', 'an index'),
  PostfixExpression(:final operator) => (operator.lexeme, 'a postfix operator'),
  AssignmentExpression() => ('=', 'an assignment'),
  AwaitExpression() => ('await', 'an await'),
  ThrowExpression() => ('throw', 'a throw'),
  SwitchExpression() => ('switch', 'a switch expression'),
  _ => (node.runtimeType.toString(), 'an expression'),
};

/// [node]'s source on one line, cut to 60 characters.
String _snippet(AstNode node) {
  final text = node.toSource().replaceAll(RegExp(r'\s+'), ' ');
  return text.length <= 60 ? text : '${text.substring(0, 59)}…';
}

/// Finds whether an expression names a declaration of the file at [path].
class _DeclaredIn extends RecursiveAstVisitor<void> {
  _DeclaredIn(this.path);

  final String path;
  var found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final element = node.element;
    if (element != null &&
        element is! PrefixElement &&
        sourcePath(element) == path) {
      found = true;
    }
  }
}
