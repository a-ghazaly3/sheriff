import 'dart:async';

import '../core/test_case.dart';
import '../gen/misuse.dart';
import 'behaviour.dart';
import 'pool.dart';

/// One kind of step in a [Behaviour]: something to do to the system under
/// test and, in the same way, to the model.
///
/// Make actions with [action]. There's nothing to construct, extend or call
/// on an action: sheriff runs it.
abstract final class Action<M, S> {
  const Action._();

  /// The action's name, as the failure report lists it in each step, for
  /// example `push(x: 10)`.
  String get name;
}

/// Another name for [Action], for Flutter test files.
///
/// Flutter's widgets library also exports a class named `Action`, so a test
/// file that imports `package:flutter/material.dart` and names sheriff's
/// [Action] gets an ambiguous name. `package:sheriff/flutter.dart` exports
/// everything `package:sheriff/sheriff.dart` does except [Action], and this
/// name for it:
///
/// ```dart
/// import 'package:flutter/material.dart';
/// import 'package:sheriff/flutter.dart';
///
/// final class CartBehaviour extends Behaviour<CartModel, Cart> {
///   @override
///   List<StatefulAction<CartModel, Cart>> get actions => [ ... ];
/// }
/// ```
typedef StatefulAction<M, S> = Action<M, S>;

/// Makes an [Action] for a [Behaviour] with model [M] and system under test
/// (SUT) [S]. [A] is the type of the action's arguments, and [R] the type
/// of what [run] returns, which [postcondition] and [outcome] get as
/// `result`.
///
/// One step that picks this action runs like this:
///
/// 1. [precondition] decides whether the action is enabled for the current
///    model. Without one, the action is always enabled.
/// 2. [args] draws the arguments through the step's [TestCase]. Label each
///    draw: the label names the argument in the failure report. Without
///    [args], the action takes no arguments, and the other functions get
///    `null`.
/// 3. [run] runs the action on the SUT. It may be `async`. What it returns
///    is the result that [postcondition] checks. Values that later actions
///    need, such as ids, go into a [Pool] from here.
/// 4. [update] makes the same change to the model. It may be `async`.
/// 5. [postcondition] checks the result against the updated model and the
///    system under test, failing the way a test does, by throwing. It may be
///    `async`. It gets the SUT after the step, so it can check state that
///    [run] doesn't return.
/// 6. [outcome], when given, names how the step came out, such as
///    `'accepted'` or `'refused'`, from the same values as [postcondition].
///    sheriff counts each outcome over the run's steps.
///
/// Then every invariant of the behaviour is checked.
///
/// A property that passes says nothing about which branches its steps took:
/// a form whose every submit was refused passes as well as one that accepted
/// some. Name the outcomes, and [cover] asks for a share of the action's
/// steps for each, as a percentage. When the run's steps don't reach it, the
/// property fails with a health check that says how many steps it needs:
///
/// ```dart
/// action('submit',
///     run: (sut, _) => sut.submit(),
///     outcome: (model, sut, _, result) =>
///         sut.state.accepted ? 'accepted' : 'refused',
///     cover: {'accepted': 5, 'refused': 5})
/// ```
///
/// An action that ran at 10 steps or more, all with the same outcome, is
/// listed as a warning in the JSON record and in verbose output.
///
/// ```dart
/// action('push',
///     args: (t) => t.draw(integers(), label: 'x'),
///     run: (sut, x) => sut.push(x),
///     update: (model, x) => model.add(x))
/// ```
///
/// An action that draws from a pool needs a precondition that the pool isn't
/// empty:
///
/// ```dart
/// action('remove',
///     precondition: (_) => !ids.isEmpty,
///     args: (t) => t.draw(ids.consume(), label: 'id'),
///     run: (sut, id) => sut.remove(id),
///     update: (model, id) => model.count--)
/// ```
///
/// It's a function, not an `Action` constructor, so that Dart infers [A]
/// from [args] and [R] from [run]: inside a `List<Action<M, S>>`, the
/// argument types of a constructor call would be inferred from the list
/// instead. So `result` has [run]'s type, also when [run] is `async`, and a
/// [run] can return a record to hand [postcondition] more than one value,
/// such as the state before the step and after it:
///
/// ```dart
/// action('submit',
///     run: (sut, _) {
///       final before = sut.state.count;
///       sut.submit();
///       return (before: before, after: sut.state.count);
///     },
///     postcondition: (model, sut, _, result) =>
///         expect(result.after, result.before + 1))
/// ```
Action<M, S> action<M, S, A, R>(
  String name, {
  bool Function(M model)? precondition,
  A Function(TestCase t)? args,
  required FutureOr<R> Function(S sut, A args) run,
  FutureOr<void> Function(M model, A args)? update,
  FutureOr<void> Function(M model, S sut, A args, R result)? postcondition,
  String Function(M model, S sut, A args, R result)? outcome,
  Map<String, double> cover = const {},
}) {
  if (name.trim().isEmpty) {
    misuse(
      'action was given an empty name. The failure report names each step '
          'by its action.',
      "action('pop', run: (sut, _) => sut.pop())",
    );
  }
  if (cover.isNotEmpty && outcome == null) {
    misuse(
      "action('$name') asks to cover outcomes ${cover.keys.join(', ')}, and "
          'has no outcome to name them. Name each step\'s outcome:',
      "action('$name', ..., outcome: (model, sut, args, result) => "
          "result == null ? 'refused' : 'accepted', cover: {...})",
    );
  }
  for (final MapEntry(key: label, value: percent) in cover.entries) {
    if (label.trim().isEmpty || !(percent > 0 && percent <= 100)) {
      misuse(
        "action('$name', cover: {'$label': $percent}): each outcome needs a "
            'name and a percentage of the steps, above 0 and at most 100.',
        "action('$name', ..., cover: {'accepted': 5})",
      );
    }
  }
  if (args == null && null is! A) {
    misuse(
      "action('$name') takes arguments of type $A, and has no args to draw "
          'them. Draw them in args:',
      "action('$name', args: (t) => t.draw(integers(), label: 'x'), ...)",
    );
  }
  return ActionImpl<M, S, A, R>(
    name,
    precondition: precondition,
    args: args,
    run: run,
    update: update,
    postcondition: postcondition,
    outcome: outcome,
    cover: cover,
  );
}

/// The [Action] that [action] makes, with the calls the stateful runner
/// needs.
///
/// Its methods take and return the arguments and the result as `Object?`,
/// and cast them to [A] and [R] inside, so the runner can hold actions of
/// different types in one list.
final class ActionImpl<M, S, A, R> extends Action<M, S> {
  /// An action called [name] made of the given functions.
  const ActionImpl(
    this.name, {
    required bool Function(M model)? precondition,
    required A Function(TestCase t)? args,
    required FutureOr<R> Function(S sut, A args) run,
    required FutureOr<void> Function(M model, A args)? update,
    required FutureOr<void> Function(M model, S sut, A args, R result)?
        postcondition,
    String Function(M model, S sut, A args, R result)? outcome,
    this.cover = const {},
  })  : _precondition = precondition,
        _args = args,
        _run = run,
        _update = update,
        _postcondition = postcondition,
        _outcome = outcome,
        super._();

  @override
  final String name;

  final bool Function(M model)? _precondition;
  final A Function(TestCase t)? _args;
  final FutureOr<R> Function(S sut, A args) _run;
  final FutureOr<void> Function(M model, A args)? _update;
  final FutureOr<void> Function(M model, S sut, A args, R result)?
      _postcondition;
  final String Function(M model, S sut, A args, R result)? _outcome;

  /// For each outcome to cover, the percentage of the action's steps that
  /// need it.
  final Map<String, double> cover;

  /// Whether the action names its outcome.
  bool get hasOutcome => _outcome != null;

  /// Whether the action may run on [model]: its precondition, or `true`.
  bool enabled(M model) => _precondition?.call(model) ?? true;

  /// Draws the arguments through [t], or `null` when the action has no
  /// `args`.
  Object? drawArgs(TestCase t) => _args?.call(t);

  /// Runs the action on [sut] with [args] from [drawArgs].
  FutureOr<Object?> runOn(S sut, Object? args) => _run(sut, args as A);

  /// Makes the action's change to [model].
  FutureOr<void> updateModel(M model, Object? args) =>
      _update?.call(model, args as A);

  /// Checks the postcondition on [model] and [sut], if there is one.
  FutureOr<void> checkPostcondition(
    M model,
    S sut,
    Object? args,
    Object? result,
  ) =>
      _postcondition?.call(model, sut, args as A, result as R);

  /// The step's outcome, or `null` when the action names none.
  String? outcomeOf(M model, S sut, Object? args, Object? result) =>
      _outcome?.call(model, sut, args as A, result as R);

  @override
  String toString() => "action('$name')";
}
