import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../errors.dart';
import '../git.dart' show lockFile;
import 'test_events.dart';

/// The functions that declare a sheriff property. A failed one is locked by
/// the source of its call, plus the top-level declarations in the same file
/// that the call uses, such as a stateful property's `Behaviour` class.
const propertyFunctions = {
  'property',
  'forAll1',
  'forAll2',
  'forAll3',
  'forAll4',
  'law1',
  'law2',
  'law3',
  'law4',
  'stateful',
};

/// The functions that run a property inside a test of its own, such as
/// `testWidgets`. A failed one is locked by the source of that test.
const embeddedPropertyFunctions = {'checkProperty'};

/// How a person, or an agent, classified a locked failure (spec §10.2):
/// `deputy triage` records it, and the report sorts failures by it. It
/// isn't part of the fingerprint, and it doesn't clear or approve anything.
enum TriageClass {
  /// A bug in the code under test.
  bug('bug'),

  /// The property is wrong: it states behaviour nobody intended.
  wrongProperty('wrong-property');

  const TriageClass(this.json);

  /// How `deputy.lock`, the report and `deputy triage` spell it.
  final String json;

  static TriageClass? byJson(String? json) =>
      values.where((c) => c.json == json).firstOrNull;
}

/// A [TriageClass] with its reason.
class Triage {
  const Triage(this.classification, this.reason);

  final TriageClass classification;

  /// Why, in a sentence or two.
  final String reason;

  Map<String, Object?> toJson() => {
    'classification': classification.json,
    'reason': reason,
  };

  static Triage? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final classification = TriageClass.byJson(
      json['classification'] as String?,
    );
    final reason = json['reason'];
    if (classification == null || reason is! String) return null;
    return Triage(classification, reason);
  }
}

/// What the lock holds about one failed property (spec §10.2).
class LockEntry {
  LockEntry({
    required this.id,
    required this.file,
    required this.name,
    required this.fingerprint,
    required this.source,
    this.wholeFile = false,
    this.fingerprintVersion = 1,
    this.line,
    this.triage,
    this.property,
    this.kind,
    this.seed,
    this.reproduce,
    this.casesBeforeFailure,
  });

  /// The id `deputy approve` takes: 8 hex digits from the file and [name].
  final String id;

  /// The test file, relative to the package root with `/` separators.
  final String file;

  /// The test's full name: its groups' names and its description.
  final String name;

  /// The SHA-256 of the property's tokens ([PropertySource.fingerprint]).
  final String fingerprint;

  /// The property's source as it was locked, so `approve` can show the diff.
  final String source;

  /// Whether [fingerprint] covers the whole test file: deputy couldn't find
  /// the property's call in it (a helper function declares it).
  final bool wholeFile;

  /// How [fingerprint] was computed: 1 for entries locked before version 2
  /// existed, [fingerprintVersion] for new ones.
  final int fingerprintVersion;

  /// The line of the property's call when it was locked, or null. It finds
  /// a property whose name isn't a plain string when its file didn't run.
  final int? line;

  /// How the failure was classified, or null when nobody has yet.
  final Triage? triage;

  /// The property's own description, from its record.
  final String? property;

  /// `property`, `forAll`, `law` or `stateful`.
  final String? kind;

  /// The seed of the run that failed, as 8 hex digits.
  final String? seed;

  /// The reproduce string of the failure.
  final String? reproduce;

  /// The `N` in `Falsified after N cases`: the replay runs at least this
  /// many cases, so it reaches the failing one whatever `SHERIFF_RUNS` the
  /// environment sets.
  final int? casesBeforeFailure;

  /// The `SHERIFF_RUNS` the replay uses: enough to reach the failing case,
  /// and never fewer than sheriff's default.
  int get replayRuns {
    final n = casesBeforeFailure ?? 0;
    return n > 100 ? n : 100;
  }

  /// The id of the property [name] in [file].
  static String idFor(String file, String name) =>
      sha256.convert(utf8.encode('$file\n$name')).toString().substring(0, 8);

  /// This entry locked as [current] is, found on [line] when given.
  LockEntry withSource(PropertySource current, {int? line}) => LockEntry(
    id: id,
    file: file,
    name: name,
    fingerprint: current.fingerprint,
    source: current.source,
    wholeFile: current.wholeFile,
    fingerprintVersion: current.version,
    line: line ?? this.line,
    triage: triage,
    property: property,
    kind: kind,
    seed: seed,
    reproduce: reproduce,
    casesBeforeFailure: casesBeforeFailure,
  );

  /// This entry with [triage] in place of its own (none when null).
  LockEntry withTriage(Triage? triage) => LockEntry(
    id: id,
    file: file,
    name: name,
    fingerprint: fingerprint,
    source: source,
    wholeFile: wholeFile,
    fingerprintVersion: fingerprintVersion,
    line: line,
    triage: triage,
    property: property,
    kind: kind,
    seed: seed,
    reproduce: reproduce,
    casesBeforeFailure: casesBeforeFailure,
  );

  Map<String, Object?> toJson() => {
    'file': file,
    'name': name,
    'property': property,
    'kind': kind,
    'line': line,
    'fingerprint': fingerprint,
    'fingerprintVersion': fingerprintVersion,
    'scope': wholeFile ? 'file' : 'property',
    'triage': triage?.toJson(),
    'seed': seed,
    'reproduce': reproduce,
    'casesBeforeFailure': casesBeforeFailure,
    'source': source,
  };

  static LockEntry fromJson(String id, Map<String, Object?> json) {
    String? string(String key) =>
        json[key] is String ? json[key]! as String : null;
    final file = string('file');
    final name = string('name');
    final fingerprint = string('fingerprint');
    if (file == null || name == null || fingerprint == null) {
      throw const FormatException('an entry needs file, name and fingerprint');
    }
    return LockEntry(
      id: id,
      file: file,
      name: name,
      fingerprint: fingerprint,
      source: string('source') ?? '',
      wholeFile: json['scope'] == 'file',
      fingerprintVersion: json['fingerprintVersion'] is int
          ? json['fingerprintVersion']! as int
          : 1,
      line: json['line'] is int ? json['line']! as int : null,
      triage: Triage.fromJson(json['triage']),
      property: string('property'),
      kind: string('kind'),
      seed: string('seed'),
      reproduce: string('reproduce'),
      casesBeforeFailure: json['casesBeforeFailure'] is int
          ? json['casesBeforeFailure']! as int
          : null,
    );
  }
}

/// `deputy.lock` at the package root: the properties that failed and may not
/// change until a person approves the change (spec §10.2, D28).
class PropertyLock {
  PropertyLock([Map<String, LockEntry>? entries]) : entries = entries ?? {};

  /// The schema id at the top of the file.
  static const schema = 'deputy.lock/1';

  final Map<String, LockEntry> entries;

  /// The test files that hold a locked property.
  Set<String> get files => {for (final e in entries.values) e.file};

  /// Reads `deputy.lock` in [root]. No file is an empty lock.
  ///
  /// Throws `lock.invalid` (exit 3) when the file isn't a lock deputy
  /// wrote.
  static PropertyLock read(String root) {
    final file = File(p.join(root, lockFile));
    if (!file.existsSync()) return PropertyLock();
    try {
      final json = jsonDecode(file.readAsStringSync());
      if (json is! Map<String, Object?> || json['schema'] != schema) {
        throw FormatException('it doesn\'t start with "schema": "$schema"');
      }
      final properties = json['properties'];
      if (properties is! Map<String, Object?>) {
        throw const FormatException('it has no "properties" object');
      }
      return PropertyLock({
        for (final MapEntry(:key, :value) in properties.entries)
          key: value is Map<String, Object?>
              ? LockEntry.fromJson(key, value)
              : throw FormatException('entry $key is not an object'),
      });
    } on FormatException catch (e) {
      throw DeputyException(
        ErrorCode.lockInvalid,
        '$lockFile is not a property lock deputy can read: ${e.message}. '
        'Someone, or an agent, edited it by hand.',
        hint:
            'Bring back the committed lock with `git checkout -- $lockFile`, '
            'then run deputy again. Review the change with `git diff '
            '$lockFile` first.',
      );
    }
  }

  /// Writes the lock to [root], or deletes the file when the lock is empty.
  void write(String root) {
    final file = File(p.join(root, lockFile));
    if (entries.isEmpty) {
      if (file.existsSync()) file.deleteSync();
      return;
    }
    final ids = entries.keys.toList()..sort();
    final json = {
      'schema': schema,
      'note':
          'Written by deputy. Each entry is a property that failed. Fix the '
          'code under test, not the property: verify removes an entry once '
          'its property passes unchanged. A changed property needs a person '
          'to run `deputy approve <id>`.',
      'properties': {for (final id in ids) id: entries[id]!.toJson()},
    };
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(json)}\n',
    );
  }
}

/// A property's source in its test file, and its fingerprint.
class PropertySource {
  PropertySource._(
    this.source,
    this.fingerprint, {
    required this.wholeFile,
    required this.version,
  });

  /// The source text: the declarations the property uses, then its call,
  /// then what it uses from the files it imports.
  final String source;

  /// The SHA-256 of the tokens, joined by spaces, so formatting and
  /// comments don't change it.
  final String fingerprint;

  /// Whether this is the whole file, because deputy couldn't find the call.
  final bool wholeFile;

  /// How [fingerprint] was computed ([fingerprintVersion] for new entries).
  final int version;
}

/// How a fingerprint is computed now (spec §10.2):
///
/// - 1, deputy 0.1 and 0.2: the call, what it uses in its file, and every
///   directive of the file.
/// - 2: the call, what it uses in its file, the imports it uses (not every
///   directive), and what it uses from the test helpers those imports
///   reach: files of the package outside `lib/`.
///
/// An entry keeps the version it was locked with until verify sees it
/// unchanged, and locks it again with this one.
const fingerprintVersion = 2;

/// The Dart files of one package, read and parsed once, so a fingerprint can
/// follow a test file's imports into the package's own files.
class LocalLibraries {
  LocalLibraries(String root, this.packageName) : root = p.normalize(root);

  /// The libraries of the package at [root], whose pubspec names it.
  factory LocalLibraries.of(String root) {
    String? name;
    try {
      final pubspec = File(p.join(root, 'pubspec.yaml')).readAsStringSync();
      name = RegExp(
        r'^name:\s*([A-Za-z0-9_]+)\s*$',
        multiLine: true,
      ).firstMatch(pubspec)?.group(1);
    } on FileSystemException {
      name = null;
    }
    return LocalLibraries(root, name);
  }

  /// The package root.
  final String root;

  /// The package's name, for its own `package:` imports. Null when unknown.
  final String? packageName;

  final _read = <String, _Library?>{};

  /// Where the import [uri] in the file [from] points: null for another
  /// package or `dart:`, else a path relative to [root] with `/`
  /// separators (it may not exist).
  String? target(String from, String uri) {
    final String path;
    if (uri.startsWith('dart:')) return null;
    if (uri.startsWith('package:')) {
      final rest = uri.substring('package:'.length);
      final slash = rest.indexOf('/');
      if (slash < 0 || packageName == null) return null;
      if (rest.substring(0, slash) != packageName) return null;
      path = p.posix.join('lib', rest.substring(slash + 1));
    } else {
      if (Uri.tryParse(uri)?.hasScheme ?? true) return null;
      path = p.posix.normalize(p.posix.join(p.posix.dirname(from), uri));
    }
    return path;
  }

  /// The library at [path], relative to [root], or null when it can't be
  /// read: it doesn't exist, or it is outside the package.
  _Library? _readLibrary(String path) => _read.putIfAbsent(path, () {
    if (path.startsWith('../') || p.posix.isAbsolute(path)) return null;
    final file = File(p.join(root, p.joinAll(p.posix.split(path))));
    if (!file.existsSync()) return null;
    try {
      return _Library.parse(path, file.readAsStringSync());
    } on FileSystemException {
      return null;
    }
  });
}

/// One parsed Dart file.
class _Library {
  _Library(this.path, this.content, this.unit);

  factory _Library.parse(String path, String content) => _Library(
    path,
    content,
    parseString(content: content, throwIfDiagnostics: false).unit,
  );

  /// Relative to the package root, with `/` separators.
  final String path;
  final String content;
  final CompilationUnit unit;

  /// The file's top-level declarations, by name.
  late final Map<String, CompilationUnitMember> declarations = {
    for (final d in unit.declarations)
      for (final name in _names(d)) name: d,
  };

  /// Whether the file is code under test (`lib/`), which the fingerprint
  /// never covers: fixing a bug there must not change a locked property.
  bool get isLib => path.startsWith('lib/');

  String text(AstNode node) => content.substring(node.offset, node.end);
}

/// Finds the property [name] in the Dart [content] of a test file.
///
/// It looks for a call to one of [propertyFunctions], or a test that calls
/// `checkProperty`, whose description, with the descriptions of the `group`
/// calls around it, is [name]. When the name isn't a plain string (a
/// `'$name …'` in a loop), it matches a call whose description, read as a
/// pattern, matches [name]: the one on [line] (the `root_line` of this
/// run's events), or else the only one that matches, or else the one on
/// [lockedLine], the line it was locked at.
///
/// [path] and [libraries] say where the file is in its package, so the
/// fingerprint can follow its imports. Without them, every import counts,
/// and no other file is read. [version] is the fingerprint's version.
///
/// Returns null when no call matches.
PropertySource? findProperty(
  String content, {
  required String name,
  int? line,
  int? lockedLine,
  String? path,
  LocalLibraries? libraries,
  int version = fingerprintVersion,
}) {
  final unit = parseString(content: content, throwIfDiagnostics: false).unit;
  final finder = _PropertyFinder(name, _EmbeddedTests.of(unit));
  unit.accept(finder);
  int lineOf(AstNode node) => unit.lineInfo.getLocation(node.offset).lineNumber;
  final call =
      finder.byName ??
      (line == null
          ? null
          : finder.patterned
                .where((c) => lineOf(c.node) == line)
                .firstOrNull
                ?.node) ??
      finder.matching.singleOrNull?.node ??
      (lockedLine == null
          ? null
          : finder.matching
                .where((c) => lineOf(c.node) == lockedLine)
                .firstOrNull
                ?.node);
  if (call == null) return null;
  final library = _Library(path ?? '', content, unit);
  return version == 1
      ? _sourceV1(library, call)
      : _Fingerprint(library, call, path == null ? null : libraries).source();
}

/// The whole file [content] as a [PropertySource]: the fallback when the
/// property's call can't be found when it is locked.
PropertySource wholeFileSource(String content) {
  final unit = parseString(content: content, throwIfDiagnostics: false).unit;
  return PropertySource._(
    content,
    _hash([_tokens(unit.beginToken, unit.endToken)]),
    wholeFile: true,
    version: fingerprintVersion,
  );
}

/// [entry]'s property as the test file holds it now, found and
/// fingerprinted as it was locked (its scope and version), or null when
/// it's gone: the file was deleted, or the property was removed or renamed.
///
/// [test] is the property's test from this run, when it ran: its line
/// finds a property whose description isn't a plain string.
PropertySource? currentSource(
  String root,
  LockEntry entry, {
  TestOutcome? test,
  LocalLibraries? libraries,
}) {
  final file = File(p.join(root, entry.file));
  if (!file.existsSync()) return null;
  final content = file.readAsStringSync();
  if (entry.wholeFile) return wholeFileSource(content);
  return findProperty(
    content,
    name: entry.name,
    line: test?.line,
    lockedLine: entry.line,
    path: entry.file,
    libraries: libraries ?? LocalLibraries.of(root),
    version: entry.fingerprintVersion,
  );
}

/// [entry]'s property as the test file holds it now, found and
/// fingerprinted as a new entry would be: by its call when deputy finds it,
/// with the current [fingerprintVersion]. The whole file when it can't find
/// the call. Null when the file is gone.
PropertySource? latestSource(
  String root,
  LockEntry entry, {
  TestOutcome? test,
  LocalLibraries? libraries,
}) {
  final file = File(p.join(root, entry.file));
  if (!file.existsSync()) return null;
  final content = file.readAsStringSync();
  return findProperty(
        content,
        name: entry.name,
        line: test?.line,
        lockedLine: entry.line,
        path: entry.file,
        libraries: libraries ?? LocalLibraries.of(root),
      ) ??
      wholeFileSource(content);
}

/// The source to lock for [test], a property that failed: its call, or the
/// whole file when the call can't be found. Null when the file is gone.
PropertySource? sourceToLock(
  String root,
  TestOutcome test, {
  LocalLibraries? libraries,
}) {
  final file = File(p.join(root, test.file!));
  if (!file.existsSync()) return null;
  final content = file.readAsStringSync();
  return findProperty(
        content,
        name: test.name,
        line: test.line,
        path: test.file,
        libraries: libraries ?? LocalLibraries.of(root),
      ) ??
      wholeFileSource(content);
}

/// What [call] can refer to in its own file: the file's top-level
/// declarations, then the locals declared before the call in the blocks
/// around it (`main`, a `group` body), the inner ones winning.
Map<String, AstNode> _scopeOf(CompilationUnit unit, AstNode call) {
  final scope = <String, AstNode>{};
  for (final d in unit.declarations) {
    for (final name in _names(d)) {
      scope[name] = d;
    }
  }
  final blocks = [
    for (AstNode? n = call.parent; n != null; n = n.parent)
      if (n is Block) n,
  ];
  for (final block in blocks.reversed) {
    for (final statement in block.statements) {
      if (statement.containsOffset(call.offset)) break;
      switch (statement) {
        case VariableDeclarationStatement(:final variables):
          for (final v in variables.variables) {
            scope[v.name.lexeme] = statement;
          }
        case FunctionDeclarationStatement(:final functionDeclaration):
          scope[functionDeclaration.name.lexeme] = statement;
        default:
      }
    }
  }
  return scope;
}

/// The declarations in [scope] that [call] uses, and those they use in
/// turn, in file order, and every name they use that [scope] doesn't hold.
({List<AstNode> used, _References unresolved}) _usedIn(
  Map<String, AstNode> scope,
  AstNode call,
) {
  final used = <AstNode>{};
  final unresolved = _References();
  final queue = <AstNode>[call];
  while (queue.isNotEmpty) {
    final node = queue.removeLast();
    final refs = _References.of(node);
    for (final name in refs.names) {
      final d = scope[name];
      if (d == null) {
        unresolved.names.add(name);
      } else if (!d.containsOffset(call.offset) && used.add(d)) {
        queue.add(d);
      }
    }
    refs.qualified.forEach(
      (prefix, names) =>
          unresolved.qualified.putIfAbsent(prefix, () => {}).addAll(names),
    );
  }
  return (
    used: used.toList()..sort((a, b) => a.offset.compareTo(b.offset)),
    unresolved: unresolved,
  );
}

/// Version 1 of the fingerprint: the call, the declarations it uses in its
/// file, and every directive of the file.
PropertySource _sourceV1(_Library library, AstNode call) {
  final unit = library.unit;
  final nodes = [..._usedIn(_scopeOf(unit, call), call).used, call];
  // The file's directives decide what every name means (an import swapped
  // for a fake), and library annotations such as `@Skip` decide whether
  // the property runs at all.
  final directives = [
    for (final d in unit.directives) ...[
      for (final a in d.metadata) _tokens(a.beginToken, a.endToken),
      _tokens(d.firstTokenAfterCommentAndMetadata, d.endToken),
    ],
  ];
  return PropertySource._(
    [
      if (unit.directives.isNotEmpty)
        library.content.substring(
          unit.directives.first.offset,
          unit.directives.last.end,
        ),
      for (final n in nodes) library.text(n),
    ].join('\n\n'),
    _hash([
      ...directives,
      for (final n in nodes) _tokens(n.beginToken, n.endToken),
    ]),
    wholeFile: false,
    version: 1,
  );
}

/// Version 2 of the fingerprint ([fingerprintVersion]).
///
/// It covers the call; the declarations it uses in its file, in turn; the
/// file's library annotations (`@Skip`, `@TestOn`); the imports that give a
/// name it uses; and, in the package's own files outside `lib/` that those
/// imports reach (test helpers, fakes), the declarations it uses and the
/// imports those use, in turn.
///
/// An import counts when it gives a name the property uses, or when deputy
/// can't tell: an import of a file in the package that can't be read, or
/// with conditional parts. An import of another package (or `dart:`) counts
/// only through a used prefix or a `show` of a used name. So adding an
/// import the property doesn't use changes nothing, and swapping one it
/// uses for a fake does.
class _Fingerprint {
  _Fingerprint(this.test, this.call, this.libraries);

  final _Library test;
  final AstNode call;

  /// Null when the test file's place in its package is unknown: then every
  /// import counts, and no other file is read.
  final LocalLibraries? libraries;

  /// Per library path: the directives that count, and the declarations.
  final _directives = <String, Set<Directive>>{};
  final _declarations = <String, Set<AstNode>>{};
  final _libraries = <String, _Library>{};

  /// The names each library has already looked up in its imports.
  final _lookedUp = <String, _References>{};

  PropertySource source() {
    final unit = test.unit;
    final local = _usedIn(_scopeOf(unit, call), call);
    _libraries[test.path] = test;
    _directives[test.path] = {
      for (final d in unit.directives)
        if (d is LibraryDirective || d is PartDirective || d is PartOfDirective)
          d,
    };
    _imports(test, local.unresolved);

    // Library annotations and the counted imports, in file order.
    final directives = [
      for (final d in unit.directives)
        if (_directives[test.path]!.contains(d)) d,
    ];
    final nodes = [...local.used, call];
    final others = _declarations.keys.where((k) => k != test.path).toList()
      ..sort();
    final parts = <String>[
      for (final d in directives) ..._directiveTokens(d),
      for (final n in nodes) _tokens(n.beginToken, n.endToken),
      for (final path in others) ...[
        'from $path',
        for (final d in _sortedDirectives(path)) ..._directiveTokens(d),
        for (final n in _sorted(path)) _tokens(n.beginToken, n.endToken),
      ],
    ];
    final text = <String>[
      if (directives.isNotEmpty) directives.map(test.text).join('\n'),
      for (final n in nodes) test.text(n),
      for (final path in others)
        [
          '// From $path:',
          for (final d in _sortedDirectives(path)) _libraries[path]!.text(d),
          for (final n in _sorted(path)) _libraries[path]!.text(n),
        ].join('\n\n'),
    ];
    return PropertySource._(
      text.join('\n\n'),
      _hash(parts),
      wholeFile: false,
      version: 2,
    );
  }

  List<AstNode> _sorted(String path) =>
      (_declarations[path] ?? const <AstNode>{}).toList()
        ..sort((a, b) => a.offset.compareTo(b.offset));

  List<Directive> _sortedDirectives(String path) =>
      (_directives[path] ?? const <Directive>{}).toList()
        ..sort((a, b) => a.offset.compareTo(b.offset));

  static List<String> _directiveTokens(Directive d) => [
    for (final a in d.metadata) _tokens(a.beginToken, a.endToken),
    _tokens(d.firstTokenAfterCommentAndMetadata, d.endToken),
  ];

  /// Looks up [wanted], the names [library] uses that it doesn't declare,
  /// in its imports: counts the imports that give one, and follows each
  /// name into the helper file that declares it.
  void _imports(_Library library, _References wanted) {
    final seen = _lookedUp.putIfAbsent(library.path, _References.new);
    final names = wanted.names.difference(seen.names);
    final qualified = <String, Set<String>>{
      for (final MapEntry(:key, :value) in wanted.qualified.entries)
        if (value.difference(seen.qualified[key] ?? const {}).isNotEmpty)
          key: value.difference(seen.qualified[key] ?? const {}),
    };
    if (names.isEmpty && qualified.isEmpty) return;
    seen.names.addAll(names);
    qualified.forEach(
      (k, v) => seen.qualified.putIfAbsent(k, () => {}).addAll(v),
    );

    final counted = _directives.putIfAbsent(library.path, () => {});
    for (final d in library.unit.directives.whereType<ImportDirective>()) {
      final uri = d.uri.stringValue;
      final prefix = d.prefix?.name;
      // The names this import could give the library.
      final Set<String> asked;
      if (prefix != null) {
        if (!names.contains(prefix) && !qualified.containsKey(prefix)) {
          continue;
        }
        asked = qualified[prefix] ?? {};
      } else {
        asked = names;
      }
      final libs = libraries;
      if (uri == null || libs == null || d.configurations.isNotEmpty) {
        // deputy can't tell what it gives.
        counted.add(d);
        continue;
      }
      final target = libs.target(library.path, uri);
      if (target == null) {
        // Another package, or `dart:`: only a used prefix or a `show` of a
        // used name says it gives one.
        final shown = {
          for (final c in d.combinators)
            if (c is ShowCombinator) ...c.shownNames.map((n) => n.name),
        };
        if (prefix != null || shown.intersection(asked).isNotEmpty) {
          counted.add(d);
        }
        continue;
      }
      final imported = libs._readLibrary(target);
      if (imported == null) {
        // A file of the package that can't be read: it may give anything.
        counted.add(d);
        continue;
      }
      final given = _exported(imported, {});
      _filter(given, d.combinators);
      final used = given.keys.toSet().intersection(asked);
      if (used.isEmpty && prefix == null) continue;
      counted.add(d);
      for (final name in used) {
        final (from, declaration) = given[name]!;
        _follow(from, declaration);
      }
    }
  }

  /// Adds [declaration], from [library], and what it uses in turn: unless
  /// [library] is code under test (`lib/`), which is never covered.
  void _follow(_Library library, CompilationUnitMember declaration) {
    if (library.isLib || library.path == test.path) return;
    _libraries[library.path] = library;
    final declarations = _declarations.putIfAbsent(library.path, () => {});
    if (!declarations.add(declaration)) return;
    final refs = _References.of(declaration);
    final unresolved = _References()..qualified.addAll(refs.qualified);
    for (final name in refs.names) {
      final d = library.declarations[name];
      if (d == null) {
        unresolved.names.add(name);
      } else if (d != declaration) {
        _follow(library, d);
      }
    }
    _imports(library, unresolved);
  }

  /// The public names [library] gives an importer: its own declarations
  /// and what it exports from the package's other files, each with the
  /// library that declares it.
  Map<String, (_Library, CompilationUnitMember)> _exported(
    _Library library,
    Set<String> visiting,
  ) {
    if (!visiting.add(library.path)) return {};
    final given = <String, (_Library, CompilationUnitMember)>{
      for (final MapEntry(:key, :value) in library.declarations.entries)
        if (!key.startsWith('_')) key: (library, value),
    };
    final libs = libraries!;
    for (final d in library.unit.directives.whereType<ExportDirective>()) {
      final uri = d.uri.stringValue;
      final target = uri == null ? null : libs.target(library.path, uri);
      final exported = target == null ? null : libs._readLibrary(target);
      if (exported == null) continue;
      final more = _exported(exported, visiting);
      _filter(more, d.combinators);
      for (final MapEntry(:key, :value) in more.entries) {
        given.putIfAbsent(key, () => value);
      }
    }
    return given;
  }

  static void _filter(Map<String, Object?> names, List<Combinator> by) {
    for (final c in by) {
      switch (c) {
        case ShowCombinator(:final shownNames):
          final shown = {for (final n in shownNames) n.name};
          names.removeWhere((k, _) => !shown.contains(k));
        case HideCombinator(:final hiddenNames):
          for (final n in hiddenNames) {
            names.remove(n.name);
          }
      }
    }
  }
}

/// The names [node] refers to: identifiers and type names, but not
/// argument labels (`settings:`), names after a `.` (`x.length`, a cascade),
/// nor the names [node] declares itself (a closure's `(xs)`, a local), so a
/// top-level declaration with the same name isn't counted as used.
///
/// [qualified] holds the names used after each prefix (`fakes.Wallet`), so
/// an import with a prefix gives only those.
class _References extends RecursiveAstVisitor<void> {
  final names = <String>{};
  final qualified = <String, Set<String>>{};
  final _declared = <String>{};

  static _References of(AstNode node) {
    final visitor = _References();
    node.accept(visitor);
    visitor.names.removeAll(visitor._declared);
    return visitor;
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final parent = node.parent;
    final member = switch (parent) {
      Label() => true,
      PropertyAccess(:final propertyName) => propertyName == node,
      PrefixedIdentifier(:final identifier) => identifier == node,
      MethodInvocation(:final methodName, :final target, :final isCascaded) =>
        methodName == node && (target != null || isCascaded),
      _ => false,
    };
    if (!member) names.add(node.name);
    switch (parent) {
      case PrefixedIdentifier(:final prefix, :final identifier)
          when identifier == node:
        qualified.putIfAbsent(prefix.name, () => {}).add(node.name);
      case MethodInvocation(:final SimpleIdentifier target, :final methodName)
          when methodName == node:
        qualified.putIfAbsent(target.name, () => {}).add(node.name);
      default:
    }
  }

  @override
  void visitNamedType(NamedType node) {
    names.add(node.name.lexeme);
    if (node.importPrefix case final prefix?) {
      names.add(prefix.name.lexeme);
      qualified.putIfAbsent(prefix.name.lexeme, () => {}).add(node.name.lexeme);
    }
    super.visitNamedType(node);
  }

  @override
  void visitFormalParameterList(FormalParameterList node) {
    for (final parameter in node.parameters) {
      if (parameter.name case final name?) _declared.add(name.lexeme);
    }
    super.visitFormalParameterList(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    _declared.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {
    _declared.add(node.functionDeclaration.name.lexeme);
    super.visitFunctionDeclarationStatement(node);
  }
}

extension on AstNode {
  bool containsOffset(int o) => offset <= o && o < end;
}

Iterable<String> _names(CompilationUnitMember d) => switch (d) {
  ClassDeclaration() => [d.namePart.typeName.lexeme],
  MixinDeclaration() => [d.name.lexeme],
  EnumDeclaration() => [d.namePart.typeName.lexeme],
  ExtensionTypeDeclaration() => [d.namePart.typeName.lexeme],
  ExtensionDeclaration(:final name?) => [name.lexeme],
  FunctionDeclaration() => [d.name.lexeme],
  TypeAlias() => [d.name.lexeme],
  TopLevelVariableDeclaration() => [
    for (final v in d.variables.variables) v.name.lexeme,
  ],
  _ => const [],
};

String _tokens(Token begin, Token end) {
  final lexemes = <String>[];
  for (Token? t = begin; t != null && !t.isEof; t = t.next) {
    lexemes.add(t.lexeme);
    if (t == end) break;
  }
  return lexemes.join(' ');
}

String _hash(List<String> parts) =>
    sha256.convert(utf8.encode(parts.join('\n'))).toString();

/// A call that declares a property, with its full name as a pattern.
class _Candidate {
  _Candidate(this.node, this.pattern);

  /// The property's call, or the test that calls `checkProperty`.
  final MethodInvocation node;

  /// The full name, with each interpolation as `.*`.
  final RegExp pattern;
}

class _PropertyFinder extends RecursiveAstVisitor<void> {
  _PropertyFinder(this.name, this.tests);

  final String name;

  /// The tests that run a property with `checkProperty`.
  final Set<MethodInvocation> tests;

  /// The descriptions of the groups around the visited node: a plain
  /// string, or a pattern (`(plain: false, text: <regexp>)`).
  final _groups = <({bool plain, String text})>[];

  /// The call whose plain full name is [name].
  MethodInvocation? byName;

  /// The calls whose full name isn't a plain string.
  final patterned = <_Candidate>[];

  /// Those of [patterned] whose pattern matches [name].
  Iterable<_Candidate> get matching =>
      patterned.where((c) => c.pattern.hasMatch(name));

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final method = node.methodName.name;
    if (tests.contains(node) ||
        (node.target == null && propertyFunctions.contains(method))) {
      final parts = [..._groups, _description(node)];
      if (parts.every((p) => p.plain)) {
        final full = parts.map((p) => p.text).where((s) => s.isNotEmpty);
        if (full.join(' ') == name) byName ??= node;
      } else {
        final pattern = parts
            .where((p) => !p.plain || p.text.isNotEmpty)
            .map((p) => p.plain ? RegExp.escape(p.text) : p.text)
            .join(' ');
        patterned.add(_Candidate(node, RegExp('^$pattern\$', dotAll: true)));
      }
      // A property nested in a property is a misuse sheriff reports: the
      // outer call is the one to lock.
      return;
    }
    if (node.target == null && method == 'group') {
      _groups.add(_description(node));
      super.visitMethodInvocation(node);
      _groups.removeLast();
      return;
    }
    super.visitMethodInvocation(node);
  }

  /// The first argument: a plain string, or else a pattern that matches
  /// what it may evaluate to.
  static ({bool plain, String text}) _description(MethodInvocation node) {
    final args = node.argumentList.arguments;
    final first = args.isEmpty ? null : args.first;
    if (first is SimpleStringLiteral || first is AdjacentStrings) {
      final value = (first! as StringLiteral).stringValue;
      if (value != null) return (plain: true, text: value);
    }
    if (first is StringInterpolation) {
      return (
        plain: false,
        text: [
          for (final e in first.elements)
            e is InterpolationString ? RegExp.escape(e.value) : '.*',
        ].join(),
      );
    }
    return (plain: false, text: '.*');
  }
}

/// Finds the tests that run a property with one of
/// [embeddedPropertyFunctions] (`checkProperty`, inside `testWidgets`):
/// deputy locks such a test whole, by the test's own name.
///
/// The test is the nearest call around it named `test` or `testWidgets`,
/// or else the nearest call with no target whose first argument is a
/// string, other than `group`.
class _EmbeddedTests extends RecursiveAstVisitor<void> {
  final tests = <MethodInvocation>{};

  static Set<MethodInvocation> of(CompilationUnit unit) {
    final visitor = _EmbeddedTests();
    unit.accept(visitor);
    return visitor.tests;
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null &&
        embeddedPropertyFunctions.contains(node.methodName.name)) {
      MethodInvocation? named;
      MethodInvocation? described;
      for (AstNode? n = node.parent; n != null; n = n.parent) {
        if (n is! MethodInvocation || n.target != null) continue;
        final name = n.methodName.name;
        if (name == 'test' || name == 'testWidgets') {
          named = n;
          break;
        }
        final args = n.argumentList.arguments;
        if (described == null &&
            name != 'group' &&
            args.isNotEmpty &&
            args.first is StringLiteral) {
          described = n;
        }
      }
      if (named ?? described case final test?) tests.add(test);
    }
    super.visitMethodInvocation(node);
  }
}

/// A locked property that changed, or was removed or renamed, since it
/// failed: `property.changed_after_failure` (exit 3).
class LockViolation {
  LockViolation(this.entry, this.current);

  final LockEntry entry;

  /// The property as it is now, or null when it's gone.
  final PropertySource? current;

  bool get removed => current == null;

  Map<String, Object?> toJson() => {
    'id': entry.id,
    'file': entry.file,
    'name': entry.name,
    'removed': removed,
  };
}

/// What `verify` did with `deputy.lock`.
class LockSummary {
  const LockSummary({
    this.locked = const [],
    this.added = const [],
    this.cleared = const [],
    this.changed = const [],
  });

  /// Every entry in the lock after the run, those [added] included.
  final List<LockEntry> locked;

  /// The properties that failed for the first time and were locked.
  final List<LockEntry> added;

  /// The properties that passed unchanged, also with the seed that failed,
  /// so the bug is fixed and the entry was removed.
  final List<LockEntry> cleared;

  /// The locked properties that changed since they failed.
  final List<LockViolation> changed;

  /// The error for [changed], or null when there's none.
  DeputyException? error() {
    if (changed.isEmpty) return null;
    final what = [
      for (final v in changed)
        '"${v.entry.name}" in ${v.entry.file} (id ${v.entry.id}) '
            '${v.removed ? 'was removed or renamed' : 'changed'}',
    ].join('; ');
    final ids = [for (final v in changed) v.entry.id];
    final files = {for (final v in changed) v.entry.file}.toList()..sort();
    return DeputyException(
      ErrorCode.propertyChangedAfterFailure,
      '${changed.length == 1 ? 'A property' : 'Properties'} locked in '
      '$lockFile after failing ${changed.length == 1 ? 'has' : 'have'} '
      'changed since: $what. A failed property is the spec: fix the code '
      'under test, not the property.',
      // Not `git checkout`: the file may be untracked, and checking it out
      // would also drop other new properties in it.
      hint:
          'To drop the change, put the property back as $lockFile stores it '
          '(each entry\'s `source`, under `properties.<id>`) in '
          '${files.join(', ')}, then run deputy again. If the change is '
          'intended, a person must review it and run '
          '${ids.map((id) => '`deputy approve $id`').join(', ')} in their own '
          'terminal.',
    );
  }

  Map<String, Object?> toJson() => {
    'locked': [
      for (final e in locked)
        {
          'id': e.id,
          'file': e.file,
          'name': e.name,
          'seed': e.seed,
          'reproduce': e.reproduce,
          'triage': e.triage?.toJson(),
        },
    ],
    'added': [for (final e in added) e.id],
    'cleared': [
      for (final e in cleared) {'id': e.id, 'file': e.file, 'name': e.name},
    ],
    'changed': [for (final v in changed) v.toJson()],
  };
}
