import '../core/action_tally.dart';
import '../core/case.dart';
import '../report/format.dart';

/// What `collect`, `classify` and `cover` recorded over a run's valid cases,
/// and what each stateful action did (spec §4.2).
///
/// Only valid cases count: rejected cases, cases that overran, and the
/// failing case don't.
final class Statistics {
  int _cases = 0;
  final Map<String, Map<String, int>> _collect = {};
  final Map<String, int> _classify = {};
  final Map<String, ({double percent, int hits})> _cover = {};
  final Map<String, double> _target = {};
  final Map<String, ActionTally> _actions = {};

  /// How many valid cases were added.
  int get cases => _cases;

  /// Adds what the valid case [t] recorded.
  void add(ConcreteTestCase t) {
    _cases++;
    t.targets.forEach(noteTarget);
    for (final MapEntry(key: name, value: tally) in t.actions.entries) {
      _actions.putIfAbsent(name, () => ActionTally.like(tally)).add(tally);
    }
    for (final (:label, :value) in t.collected) {
      final counts = _collect.putIfAbsent(label, () => {});
      final key = '$value';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    for (final MapEntry(key: label, value: held) in t.classified.entries) {
      _classify[label] = (_classify[label] ?? 0) + (held ? 1 : 0);
    }
    for (final MapEntry(key: label, value: (:percent, :hit))
        in t.covered.entries) {
      final previous = _cover[label];
      _cover[label] = (
        // A label asked for with different percentages needs the highest.
        percent: previous == null || percent > previous.percent
            ? percent
            : previous.percent,
        hits: (previous?.hits ?? 0) + (hit ? 1 : 0),
      );
    }
  }

  /// Records [score] for the `target` [label], keeping the highest.
  void noteTarget(String label, double score) {
    final previous = _target[label];
    if (previous == null || score > previous) _target[label] = score;
  }

  /// The highest score each `target` label reached.
  Map<String, double> get targets => Map.unmodifiable(_target);

  /// The cases a `cover` label needs out of [cases]: [percent] of them, rounded
  /// up.
  int _needed(double percent) => (percent * _cases / 100).ceil();

  /// The `cover` labels that held in fewer cases than they asked for.
  List<String> get uncovered => [
        for (final MapEntry(key: label, value: (:percent, :hits))
            in _cover.entries)
          if (hits < _needed(percent)) label,
      ];

  /// The cover health-check message, or `null` when every `cover` label
  /// held in as many cases as it asked for (spec §3.4).
  String? coverFailure() {
    final missed = uncovered;
    if (missed.isEmpty) return null;
    return [
      for (final label in missed)
        't.cover(${_number(_cover[label]!.percent)}, ..., '
            "'${_escape(label)}') held in ${grouped(_cover[label]!.hits)} of "
            '${grouped(_cases)} cases, and needs '
            '${grouped(_needed(_cover[label]!.percent))}.',
      'Draw more cases where ${missed.length == 1 ? 'it holds' : 'they hold'}, '
          'for example by mixing in a generator that makes them:',
      '    oneOf([generator, generatorWhereItHolds])',
    ].join('\n');
  }

  /// The stateful health-check message, or `null` when every random action
  /// ran and every outcome an action covers came out at enough of its steps
  /// (spec §3.4).
  String? actionFailure() {
    final dead = [
      for (final MapEntry(key: name, value: tally) in _actions.entries)
        if (tally.random &&
            tally.ran == 0 &&
            tally.enabled == 0 &&
            tally.disabled > 0)
          (name: name, steps: tally.disabled),
    ];
    final short = [
      for (final MapEntry(key: name, value: tally) in _actions.entries)
        for (final MapEntry(key: outcome, value: percent)
            in tally.cover.entries)
          if ((tally.outcomes[outcome] ?? 0) < tally.needed(percent))
            (name: name, outcome: outcome, tally: tally, percent: percent),
    ];
    if (dead.isEmpty && short.isEmpty) return null;
    return [
      for (final (:name, :steps) in dead)
        "action('${_escape(name)}') never ran: its precondition was false at "
            'all ${grouped(steps)} steps of ${grouped(_cases)} '
            '${_cases == 1 ? 'case' : 'cases'}.',
      for (final (:name, :outcome, :tally, :percent) in short)
        "action('${_escape(name)}') came out '${_escape(outcome)}' at "
            '${grouped(tally.outcomes[outcome] ?? 0)} of '
            '${grouped(tally.ran)} steps, and needs '
            '${grouped(tally.needed(percent))} (cover: '
            "{'${_escape(outcome)}': ${_number(percent)}}).",
      'Add steps that lead there, for example an action that sets up what '
          '${dead.length + short.length == 1 ? 'it needs' : 'they need'}:',
      "    action('prepare', run: (sut, _) => ..., update: (model, _) => ...)",
    ].join('\n');
  }

  /// An action that ran at this many steps or more, all with one outcome,
  /// gets a warning that it never came out another way.
  static const oneOutcomeSteps = 10;

  /// What a passing run should still be told: actions that were enabled but
  /// never picked, and actions that named the same outcome at every step.
  List<String> get warnings => [
        for (final MapEntry(key: name, value: tally) in _actions.entries)
          if (tally.random && tally.ran == 0 && tally.enabled > 0)
            "action('${_escape(name)}') never ran, though it was enabled at "
                '${grouped(tally.enabled)} '
                '${tally.enabled == 1 ? 'step' : 'steps'}: run more cases '
                'or steps.'
          else if (tally.hasOutcome &&
              tally.ran >= oneOutcomeSteps &&
              tally.outcomes.length == 1)
            "action('${_escape(name)}') came out "
                "'${_escape(tally.outcomes.keys.single)}' at all "
                '${grouped(tally.ran)} steps that ran it. If it can come out '
                'another way, add steps where it does, and cover them: '
                "cover: {'<other outcome>': 5}.",
      ];

  /// The record's `statistics` object: for each `collect` label, how many
  /// times each value was collected, as `{"length": {"0": 12, "1": 30}}`.
  Map<String, Object?> toJson() => <String, Object?>{
        'collect': <String, Object?>{
          for (final MapEntry(key: label, value: counts) in _collect.entries)
            label: <String, Object?>{...counts},
        },
        'classify': <String, Object?>{..._classify},
        'cover': <Object?>[
          for (final MapEntry(key: label, value: (:percent, :hits))
              in _cover.entries)
            <String, Object?>{
              'label': label,
              'percent': percent,
              'cases': hits,
              'met': hits >= _needed(percent),
            },
        ],
        // Only when some case called target, so older records are unchanged.
        if (_target.isNotEmpty) 'target': <String, Object?>{..._target},
        // Only for a stateful property.
        if (_actions.isNotEmpty)
          'actions': <String, Object?>{
            for (final MapEntry(key: name, value: tally) in _actions.entries)
              name: _actionJson(tally),
          },
        if (warnings case final warnings when warnings.isNotEmpty)
          'warnings': warnings,
      };

  static Map<String, Object?> _actionJson(ActionTally tally) =>
      <String, Object?>{
        'ran': tally.ran,
        'enabled': tally.enabled,
        'disabled': tally.disabled,
        if (tally.hasOutcome) 'outcomes': _outcomes(tally),
        if (tally.cover.isNotEmpty)
          'cover': <Object?>[
            for (final MapEntry(key: outcome, value: percent)
                in tally.cover.entries)
              <String, Object?>{
                'outcome': outcome,
                'percent': percent,
                'steps': tally.outcomes[outcome] ?? 0,
                'met': (tally.outcomes[outcome] ?? 0) >= tally.needed(percent),
              },
          ],
      };

  /// Each outcome's count, in the order they first came out, then each
  /// covered outcome that never did, at 0.
  static Map<String, int> _outcomes(ActionTally tally) => {
        ...tally.outcomes,
        for (final outcome in tally.cover.keys)
          if (!tally.outcomes.containsKey(outcome)) outcome: 0,
      };

  /// The lines a verbose passing run prints after its wording, one per
  /// label, such as `  length: 0 (12), 1 (30)`. Values are listed from
  /// most to least collected.
  List<String> lines() => [
        for (final MapEntry(key: label, value: counts) in _collect.entries)
          '  $label: ${_byCount(counts)}',
        for (final MapEntry(key: label, value: count) in _classify.entries)
          '  $label: ${grouped(count)} of ${grouped(_cases)} cases',
        for (final MapEntry(key: label, value: (:percent, :hits))
            in _cover.entries)
          '  $label: ${grouped(hits)} of ${grouped(_cases)} cases '
              '(needs ${grouped(_needed(percent))})',
        for (final MapEntry(key: label, value: best) in _target.entries)
          '  target $label: ${_number(best)}',
        for (final MapEntry(key: name, value: tally) in _actions.entries)
          '  action $name: ran ${grouped(tally.ran)} '
              '${tally.ran == 1 ? 'time' : 'times'}'
              '${tally.disabled == 0 ? '' : ', disabled at '
                  '${grouped(tally.disabled)} '
                  '${tally.disabled == 1 ? 'step' : 'steps'}'}'
              '${tally.hasOutcome ? ': ${_outcomeText(tally)}' : ''}',
        for (final warning in warnings) '  warning: $warning',
      ];

  /// The outcomes of [tally] as `refused 203, accepted 14 (needs 11)`.
  static String _outcomeText(ActionTally tally) => [
        for (final MapEntry(key: outcome, value: count)
            in _outcomes(tally).entries)
          '$outcome ${grouped(count)}${_needs(tally, outcome)}',
      ].join(', ');

  static String _needs(ActionTally tally, String outcome) {
    final percent = tally.cover[outcome];
    return percent == null ? '' : ' (needs ${grouped(tally.needed(percent))})';
  }
}

/// [value] without a trailing `.0` when it's whole, such as `10` or `2.5`.
String _number(double value) =>
    value == value.truncateToDouble() ? '${value.toInt()}' : '$value';

String _escape(String text) =>
    text.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

String _byCount(Map<String, int> counts) {
  // Ties keep the order values were first collected in.
  final entries = counts.entries.indexed.toList()
    ..sort((a, b) {
      final byCount = b.$2.value.compareTo(a.$2.value);
      return byCount != 0 ? byCount : a.$1.compareTo(b.$1);
    });
  return entries.map((e) => '${e.$2.key} (${e.$2.value})').join(', ');
}
