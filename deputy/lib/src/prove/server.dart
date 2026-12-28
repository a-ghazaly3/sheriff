/// The model server, `Server.lean` (spec §7.5).
library;

import 'law.dart';
import 'names.dart';
import 'project.dart';

/// `Server.lean` for [laws]: a JSON-lines server for every model function
/// the laws call, and `Assume.<id>` and `Check.<id>` of every law, applied to
/// the models (spec §7.5).
///
/// It reads `{"fn": "<name>", "args": ["…", …]}` lines until end of input
/// and answers each with `{"ok": "…"}`, or `{"error": "…"}` for a request it
/// can't serve. Values travel as strings: an `int` in decimal, a `bool` as
/// `true` or `false`, an enum value by its Dart name.
///
/// The server elaborates with the agent's models in scope, so it uses no
/// notation of its own beyond core Lean, and names every function in full.
String serverLean(List<Law> laws) {
  final models = _distinctModels(laws);
  final enums = _distinctEnums(laws, models);
  final modules = {for (final m in models) m.module}.toList()..sort();
  return [
    generatedHeader,
    'import Lean.Data.Json',
    'import Generated.Statements',
    for (final module in modules) 'import $module',
    '',
    'namespace Server',
    '',
    _scalarCodecs,
    for (final e in enums) _enumCodec(e),
    _call(laws, models),
    _loop,
    'end Server',
    '',
    'def main : IO Unit := do',
    '  Server.loop (← IO.getStdin) (← IO.getStdout)',
    '',
  ].join('\n');
}

/// Every model function [laws] call, once each, in order of first use.
List<ModelFunction> _distinctModels(List<Law> laws) {
  final models = <ModelFunction>[];
  for (final law in laws) {
    for (final m in law.models) {
      if (!models.any(m.sameAs)) models.add(m);
    }
  }
  return models;
}

/// Every enum the server decodes or encodes, once each, by Lean name.
List<EnumType> _distinctEnums(List<Law> laws, List<ModelFunction> models) {
  final enums = <String, EnumType>{};
  for (final law in laws) {
    for (final e in law.enums) {
      enums.putIfAbsent(e.lean, () => e);
    }
  }
  for (final m in models) {
    for (final t in [...m.parameters, m.returns]) {
      if (t case final EnumType e) enums.putIfAbsent(e.lean, () => e);
    }
  }
  return enums.values.toList();
}

const _scalarCodecs = r'''
def decodeInt (s : String) : Except String Int64 :=
  match String.toInt? s with
  | some i =>
    if -9223372036854775808 ≤ i ∧ i ≤ 9223372036854775807 then
      Except.ok (Int64.ofInt i)
    else
      Except.error s!"{s} is outside the 64-bit int range"
  | none => Except.error s!"{s} is not an int"

def encodeInt (x : Int64) : String := Int.repr (Int64.toInt x)

def decodeBool (s : String) : Except String Bool :=
  match s with
  | "true" => Except.ok true
  | "false" => Except.ok false
  | _ => Except.error s!"{s} is not a bool"

def encodeBool (b : Bool) : String := if b then "true" else "false"
''';

/// The decoder and encoder of [e], named after its Dart name.
String _enumCodec(EnumType e) {
  final decode = _decoder(e);
  final encode = _encoder(e);
  return [
    'def $decode (s : String) : Except String ${e.lean} :=',
    '  match s with',
    for (final v in e.values)
      '  | ${_string(v)} => Except.ok ${e.leanValue(v)}',
    '  | _ => Except.error s!"{s} is not a value of ${e.name}"',
    '',
    'def $encode : ${e.lean} → String',
    for (final v in e.values) '  | ${e.leanValue(v)} => ${_string(v)}',
    '',
  ].join('\n');
}

String _decoder(LawType type) => switch (type) {
  IntType() => 'Server.decodeInt',
  BoolType() => 'Server.decodeBool',
  EnumType(:final name) => leanIdent('decodeEnum_$name'),
};

String _encoder(LawType type) => switch (type) {
  IntType() => 'Server.encodeInt',
  BoolType() => 'Server.encodeBool',
  EnumType(:final name) => leanIdent('encodeEnum_$name'),
};

/// [type]'s decoder or encoder by its full name, for use outside its
/// definition.
String _qualified(String name) =>
    name.startsWith('Server.') ? name : 'Server.$name';

/// The dispatch from a request's function name and arguments to a value.
String _call(List<Law> laws, List<ModelFunction> models) {
  final cases = [
    for (final m in models)
      _case(m.lean, m.parameters, m.returns, m.lean, const []),
    for (final law in laws) ...[
      _case(
        law.assume,
        [for (final p in law.parameters) p.type],
        const BoolType(),
        law.assume,
        [for (final m in law.models) m.lean],
      ),
      _case(
        law.check,
        [for (final p in law.parameters) p.type],
        const BoolType(),
        law.check,
        [for (final m in law.models) m.lean],
      ),
    ],
  ];
  return [
    'def call (fn : String) (args : Array String) : Except String String :=',
    '  match fn, args with',
    ...cases,
    '  | _, _ => Except.error',
    '      s!"no function {fn} that takes {args.size} arguments"',
    '',
  ].join('\n');
}

/// One case of `call`: [wire] with one argument per [parameters], decoded,
/// passed to [function] after [models], and its [returns] value encoded.
String _case(
  String wire,
  List<LawType> parameters,
  LawType returns,
  String function,
  List<String> models,
) {
  final names = [for (var i = 0; i < parameters.length; i++) 'a$i'];
  final arguments = [
    ...models,
    for (var i = 0; i < parameters.length; i++)
      '(← ${_qualified(_decoder(parameters[i]))} ${names[i]})',
  ];
  return [
    '  | ${_string(wire)}, #[${names.join(', ')}] => do',
    '    return ${_qualified(_encoder(returns))} '
        '(${[function, ...arguments].join(' ')})',
  ].join('\n');
}

const _loop = r'''
def handle (line : String) : Lean.Json :=
  let answer : Except String String := do
    let request ← Lean.Json.parse line
    let fn ← Lean.Json.getObjValAs? request String "fn"
    let args ← Lean.Json.getObjValAs? request (Array String) "args"
    Server.call fn args
  match answer with
  | Except.ok value => Lean.Json.mkObj [("ok", Lean.Json.str value)]
  | Except.error message => Lean.Json.mkObj [("error", Lean.Json.str message)]

partial def loop (stdin : IO.FS.Stream) (stdout : IO.FS.Stream) : IO Unit := do
  let line ← stdin.getLine
  if line.isEmpty then return
  stdout.putStrLn (Lean.Json.compress (Server.handle (String.trimAsciiEnd line).toString))
  stdout.flush
  Server.loop stdin stdout
''';

/// [text] as a Lean string literal. Dart names and law ids hold no `"` or
/// `\`, but they are escaped anyway.
String _string(String text) =>
    '"${text.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
