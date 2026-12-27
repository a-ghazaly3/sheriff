import '../errors.dart';
import '../git.dart' show lockFile;
import '../output.dart';
import '../package.dart';
import '../verify/lock.dart';
import 'deputy_command.dart';

/// `deputy triage <id> <bug|wrong-property> <reason>`: records how a locked
/// failure was classified (spec §10.2).
///
/// It writes the classification and the reason into the entry's `triage`
/// in `deputy.lock`, which the report sorts failures by. It changes nothing
/// else: the fingerprint, the seed and the source stay, the property stays
/// locked, and changing it still needs a person to run `deputy approve`.
/// So an agent may run it.
class TriageCommand extends DeputyCommand {
  TriageCommand(super.session) {
    argParser.addFlag(
      'clear',
      negatable: false,
      help: 'Remove the entry\'s classification.',
    );
  }

  @override
  String get name => 'triage';

  @override
  String get description =>
      'Record whether a locked failure is a bug in the code under test or a '
      'wrong property, and why.\n\n'
      'The report lists the two apart. It changes nothing else in '
      '$lockFile: the property stays locked, and changing it still needs '
      '`deputy approve`.';

  @override
  String get arguments => '<id> <bug|wrong-property> <reason>';

  @override
  List<String> get examples => [
    "deputy triage 7d253bdf wrong-property 'The tolerance is one cent, but "
        "the property allows none.'",
    "deputy triage d84e72f5 bug 'Rounds half-cents down.' --json",
    'deputy triage 7d253bdf --clear',
  ];

  @override
  Future<CommandResult> execute() async {
    final rest = argResults!.rest;
    final clear = argResults!.flag('clear');
    if (rest.isEmpty) {
      throw usageError(
        '`deputy triage` takes the id of a locked property, e.g. '
        "`deputy triage <id> bug 'Rounds half-cents down.'`.",
      );
    }
    final id = rest.first;
    final Triage? triage;
    if (clear) {
      if (rest.length != 1) {
        throw usageError(
          '`deputy triage <id> --clear` takes only the id: '
          '`deputy triage $id --clear`.',
        );
      }
      triage = null;
    } else {
      final classes = TriageClass.values.map((c) => c.json).join(' or ');
      final classification = rest.length < 2
          ? null
          : TriageClass.byJson(rest[1]);
      final reason = rest.length < 3 ? '' : rest.sublist(2).join(' ').trim();
      if (classification == null || reason.isEmpty) {
        throw usageError(
          '`deputy triage` takes an id, $classes, and the reason: '
          "`deputy triage $id wrong-property 'The property allows no "
          "rounding, but the spec allows one cent.'`.",
        );
      }
      triage = Triage(classification, reason);
    }

    final package = DartPackage.read(host.workingDirectory);
    final lock = PropertyLock.read(package.root);
    final entry = lock.entries[id];
    if (entry == null) {
      final ids = lock.entries.keys.toList()..sort();
      throw DeputyException(
        ErrorCode.lockUnknownId,
        'There is no property with id $id in $lockFile.',
        hint: ids.isEmpty
            ? '$lockFile locks no property, so there\'s nothing to triage.'
            : 'The locked ids are ${ids.join(', ')}. Run `deputy triage '
                  '<id> …` with one of them.',
      );
    }
    final updated = entry.withTriage(triage);
    lock.entries[id] = updated;
    lock.write(package.root);
    return TriageResult(updated);
  }
}

/// The result of `deputy triage` (`deputy.triage/1`).
class TriageResult implements CommandResult {
  TriageResult(this.entry);

  final LockEntry entry;

  @override
  String get command => 'triage';

  @override
  int get exitCode => ExitCodes.ok;

  @override
  Map<String, Object?> toJson() => {
    'id': entry.id,
    'file': entry.file,
    'name': entry.name,
    'triage': entry.triage?.toJson(),
  };

  @override
  List<String> toLines(Style style) => [
    switch (entry.triage) {
      null =>
        '"${entry.name}" (id ${entry.id}) has no classification now. It '
            'stays locked.',
      Triage(:final classification, :final reason) =>
        '"${entry.name}" (id ${entry.id}) is classified as '
            '${classification.json}: $reason It stays locked: '
            '${classification == TriageClass.bug ? 'fix the code under test until it passes' : 'a person must approve a change to it with `deputy approve ${entry.id}`'}.',
    },
  ];
}
