/// sheriff for Flutter test files: everything `package:sheriff/sheriff.dart`
/// exports except `Action`, which Flutter's widgets library exports too.
///
/// A stateful behaviour names the type of its actions [StatefulAction]
/// instead, so a test file imports Flutter and sheriff with no `hide`:
///
/// ```dart
/// import 'package:flutter/material.dart';
/// import 'package:flutter_test/flutter_test.dart';
/// import 'package:sheriff/flutter.dart';
///
/// final class CounterBehaviour extends Behaviour<CounterModel, Counter> {
///   @override
///   List<StatefulAction<CounterModel, Counter>> get actions => [
///         action('increment',
///             run: (sut, _) => sut.increment(),
///             update: (model, _) => model.value++),
///       ];
///   // harness, initial and properties as with package:sheriff/sheriff.dart
/// }
/// ```
///
/// It doesn't depend on Flutter: sheriff stays pure Dart.
library;

// Imported only so the reference in the doc comment above resolves.
import 'src/stateful/action.dart';

export 'sheriff.dart' hide Action;
export 'src/stateful/action.dart' show StatefulAction;
