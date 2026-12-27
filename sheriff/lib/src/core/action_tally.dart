/// What one stateful action did, in one case or summed over a run
/// (spec §4.2).
final class ActionTally {
  /// A tally of nothing yet, for an action that asks for [cover], is
  /// [random] (one the generate phase can pick) and [hasOutcome].
  ActionTally({
    required this.cover,
    required this.random,
    required this.hasOutcome,
  });

  /// An empty tally for the same action as [other], to sum cases into.
  ActionTally.like(ActionTally other)
      : this(
          cover: other.cover,
          random: other.random,
          hasOutcome: other.hasOutcome,
        );

  /// For each outcome the action's `cover:` asks for: the percentage of its
  /// steps that need it.
  final Map<String, double> cover;

  /// Whether the action is in `actions`, so random steps can pick it. An
  /// action only in `initialActions` or `finalActions` isn't.
  final bool random;

  /// Whether the action names its outcome, with `outcome:`.
  final bool hasOutcome;

  /// The steps that ran the action, fixed steps included.
  int ran = 0;

  /// The random steps at which its precondition was true, whether or not it
  /// was picked.
  int enabled = 0;

  /// The steps at which its precondition was false.
  int disabled = 0;

  /// For each outcome `outcome:` returned: at how many steps.
  final Map<String, int> outcomes = {};

  /// Adds [other]'s counts to these.
  void add(ActionTally other) {
    ran += other.ran;
    enabled += other.enabled;
    disabled += other.disabled;
    for (final MapEntry(key: outcome, value: count) in other.outcomes.entries) {
      outcomes[outcome] = (outcomes[outcome] ?? 0) + count;
    }
  }

  /// The steps an outcome that asks for [percent] needs: that share of
  /// [ran], rounded up.
  int needed(double percent) => (percent * ran / 100).ceil();
}
