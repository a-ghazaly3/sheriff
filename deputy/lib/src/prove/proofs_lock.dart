/// `proofs/deputy.lock`: the proven laws and what their verdicts rest on
/// (spec §7.8).
library;

import 'dart:convert';
import 'dart:io';

import '../errors.dart';
import 'law.dart';
import 'project.dart';
import 'refinement.dart';

/// The lock's schema id.
const proofsLockSchema = 'deputy.proofs/1';

/// One model function a proven law calls, as it was when refinement passed.
final class LockedModel {
  const LockedModel({
    required this.library,
    required this.name,
    required this.sourceHash,
  });

  factory LockedModel.of(ModelFunction model) => LockedModel(
    library: model.library,
    name: model.name,
    sourceHash: model.sourceHash,
  );

  factory LockedModel.fromJson(Map<String, Object?> json) => LockedModel(
    library: json['library']! as String,
    name: json['name']! as String,
    sourceHash: json['sourceHash']! as String,
  );

  final String library;
  final String name;
  final String sourceHash;

  /// Whether [model] is this function with the same source.
  bool matches(ModelFunction model) =>
      model.library == library &&
      model.name == name &&
      model.sourceHash == sourceHash;

  Map<String, Object?> toJson() => {
    'library': library,
    'name': name,
    'sourceHash': sourceHash,
  };
}

/// A proven law's entry.
final class ProofEntry {
  const ProofEntry({
    required this.id,
    required this.file,
    required this.name,
    required this.theorem,
    required this.lawHash,
    required this.statementHash,
    required this.models,
    required this.codeHash,
    required this.modelsHash,
    required this.toolchain,
    required this.platform,
    required this.evidence,
  });

  factory ProofEntry.fromJson(String id, Map<String, Object?> json) {
    T field<T>(String key) => switch (json[key]) {
      final T value => value,
      _ => throw FormatException('the entry $id has no valid `$key`'),
    };
    return ProofEntry(
      id: id,
      file: field<String>('file'),
      name: field<String>('name'),
      theorem: field<String>('theorem'),
      lawHash: field<String>('lawHash'),
      statementHash: field<String>('statementHash'),
      models: [
        for (final m in field<List<Object?>>('models'))
          LockedModel.fromJson((m! as Map).cast()),
      ],
      codeHash: field<String>('codeHash'),
      modelsHash: field<String>('modelsHash'),
      toolchain: field<String>('toolchain'),
      platform: field<String>('platform'),
      evidence: RefinementEvidence.fromJson(
        field<Map<String, Object?>>('evidence'),
      ),
    );
  }

  final String id;

  /// The law's test file, relative to the package root.
  final String file;

  /// The law's full name.
  final String name;

  final String theorem;
  final String lawHash;
  final String statementHash;
  final List<LockedModel> models;

  /// [treeHash] of the package's `lib/` when refinement passed: the model
  /// functions and everything they may call.
  final String codeHash;

  /// [ProofsProject.modelsHash] when refinement passed.
  final String modelsHash;

  /// The Lean toolchain the proof was checked with.
  final String toolchain;

  /// Where the proof applies: `vm`, since the models use native 64-bit ints
  /// (D35).
  final String platform;

  /// The refinement evidence (spec §7.6).
  final RefinementEvidence evidence;

  Map<String, Object?> toJson() => {
    'file': file,
    'name': name,
    'theorem': theorem,
    'lawHash': lawHash,
    'statementHash': statementHash,
    'models': [for (final m in models) m.toJson()],
    'codeHash': codeHash,
    'modelsHash': modelsHash,
    'toolchain': toolchain,
    'platform': platform,
    'evidence': evidence.toJson(),
  };
}

/// The proofs lock of one `proofs/` project.
final class ProofsLock {
  ProofsLock(this.entries);

  /// The lock at [path], or an empty one when there is none.
  ///
  /// Throws `lock.invalid` when the file isn't a proofs lock.
  factory ProofsLock.read(String path) {
    final file = File(path);
    if (!file.existsSync()) return ProofsLock({});
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      if (json['schema'] != proofsLockSchema) {
        throw FormatException('its schema is ${json['schema']}');
      }
      final laws = (json['laws']! as Map).cast<String, Object?>();
      return ProofsLock({
        for (final MapEntry(:key, :value) in laws.entries)
          key: ProofEntry.fromJson(key, (value! as Map).cast()),
      });
    } on Object catch (e) {
      throw DeputyException(
        ErrorCode.lockInvalid,
        '$path isn\'t a proofs lock deputy can read: $e.',
        hint:
            'Restore it from git (`git checkout -- proofs/deputy.lock`), or '
            'delete it and run `deputy prove` again to prove the laws anew.',
      );
    }
  }

  /// The entries, by law id.
  final Map<String, ProofEntry> entries;

  /// Records [law] as proven, with [statementHash], the hashes of the code
  /// and models refinement checked, and its [evidence].
  void prove(
    Law law, {
    required String statementHash,
    required String codeHash,
    required String modelsHash,
    required RefinementEvidence evidence,
  }) {
    entries[law.id] = ProofEntry(
      id: law.id,
      file: law.file,
      name: law.name,
      theorem: law.theorem,
      lawHash: law.lawHash,
      statementHash: statementHash,
      models: [for (final m in law.models) LockedModel.of(m)],
      codeHash: codeHash,
      modelsHash: modelsHash,
      toolchain: leanToolchain,
      platform: 'vm',
      evidence: evidence,
    );
  }

  /// Writes the lock to [path], entries sorted by id, so it diffs well.
  void write(String path) {
    final ids = entries.keys.toList()..sort();
    File(path).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({
        'schema': proofsLockSchema,
        'laws': {for (final id in ids) id: entries[id]!.toJson()},
      })}\n',
    );
  }
}
