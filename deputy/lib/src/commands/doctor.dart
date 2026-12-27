import '../config.dart';
import '../doctor/checks.dart';
import '../errors.dart';
import '../output.dart';
import '../package.dart';
import 'deputy_command.dart';

/// `deputy doctor`: reports everything that blocks a run, in one place
/// (spec §10.2).
///
/// It changes nothing. Each check reports ok, warn, fail or skipped, with a
/// hint for warn and fail. A failed check blocks a run, and doctor then
/// exits with 4.
class DoctorCommand extends DeputyCommand {
  DoctorCommand(super.session) {
    argParser.addOption(
      'for',
      help:
          'Check only what one command needs. Without it, doctor checks for '
          'the configured agent.',
      allowed: [for (final p in DoctorPurpose.values) p.name],
      allowedHelp: {
        'generate':
            '`deputy generate` and `verify --agent`: the agent runs, so git '
            'must be clean.',
        'verify':
            '`deputy verify` without --agent: no agent runs, so git and the '
            'agent CLI are skipped.',
      },
    );
  }

  @override
  String get name => 'doctor';

  @override
  String get description =>
      'Check the setup: the Dart and Flutter SDKs, sheriff in the package, a '
      'clean git work tree, the agent CLI, and the skills.\n\n'
      'Each check reports ok, warn or fail, with a hint, or skipped when it '
      'doesn\'t apply. Exits with 4 when a check blocks a run. Run it from '
      'the package root. It changes nothing.';

  @override
  String get arguments => '';

  @override
  bool get takesArguments => false;

  @override
  List<String> get examples => [
    'deputy doctor',
    'deputy doctor --for verify',
    'deputy doctor --json',
  ];

  @override
  Future<CommandResult> execute() async {
    final package = DartPackage.read(host.workingDirectory);
    final purpose = switch (argResults!.option('for')) {
      final String name => DoctorPurpose.values.byName(name),
      null => null,
    };
    final doctor = Doctor(
      package: package,
      processes: host.processes,
      environment: host.environment,
      purpose: purpose,
    );
    final checks = await doctor.run();
    return DoctorResult(
      package: package,
      agent: doctor.configuredAgent,
      purpose: purpose,
      checks: checks,
    );
  }
}

/// The result of `deputy doctor` (`deputy.doctor/1`).
class DoctorResult implements CommandResult {
  DoctorResult({
    required this.package,
    required this.agent,
    required this.checks,
    this.purpose,
  });

  /// What `--for` asked to check for, or null.
  final DoctorPurpose? purpose;

  final DartPackage package;

  /// The configured agent, or null when `deputy.yaml` is invalid.
  final AgentName? agent;

  final List<DoctorCheck> checks;

  int count(CheckStatus status) =>
      checks.where((c) => c.status == status).length;

  /// Whether a check failed, so a run would stop.
  bool get blocked => count(CheckStatus.fail) > 0;

  @override
  String get command => 'doctor';

  @override
  int get exitCode => blocked ? ExitCodes.blocked : ExitCodes.ok;

  @override
  Map<String, Object?> toJson() => {
    'package': {
      'name': package.name,
      'root': package.root,
      'flutter': package.isFlutter,
    },
    'agent': agent?.name,
    'for': purpose?.name,
    'checks': [for (final c in checks) c.toJson()],
    'summary': {for (final s in CheckStatus.values) s.name: count(s)},
    'blocked': blocked,
  };

  @override
  List<String> toLines(Style style) {
    final width = checks.fold(0, (w, c) => c.id.length > w ? c.id.length : w);
    final indent = ' ' * (6 + width + 1);
    final lines = <String>[];
    for (final c in checks) {
      final label = switch (c.status) {
        CheckStatus.ok => style.green('ok    '),
        CheckStatus.warn => style.yellow('warn  '),
        CheckStatus.fail => style.red(style.bold('fail  ')),
        CheckStatus.skipped => style.dim('skip  '),
      };
      lines.add('$label${c.id.padRight(width)} ${c.message}');
      if (c.hint case final String hint) {
        lines.add('$indent${style.bold('hint')}: $hint');
      }
    }
    final fails = count(CheckStatus.fail);
    final warns = count(CheckStatus.warn);
    String plural(int n, String word) => '$n $word${n == 1 ? '' : 's'}';
    lines
      ..add('')
      ..add(
        fails > 0
            ? '${plural(fails, 'check')} failed: deputy can\'t run until '
                  '${fails == 1 ? 'it is' : 'they are'} fixed.'
            : warns > 0
            ? 'Nothing blocks a run. ${plural(warns, 'warning')} above.'
            : 'Ready: nothing to fix.',
      );
    return lines;
  }
}
