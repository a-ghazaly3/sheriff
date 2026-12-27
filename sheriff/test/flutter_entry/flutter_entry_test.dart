// package:sheriff/flutter.dart exports everything but `Action`, so it sits
// next to Flutter's widgets library, which exports an `Action` of its own,
// with no `hide` (D38).
import 'package:sheriff/flutter.dart';
import 'package:sheriff/sheriff.dart' as sheriff;
import 'package:test/test.dart';

import 'fake_widgets.dart';

final class _Counter {
  int value = 0;
}

final class _CounterBehaviour extends Behaviour<_Counter, _Counter> {
  @override
  Harness<_Counter> get harness => Harness(create: _Counter.new);

  @override
  _Counter initial() => _Counter();

  @override
  List<StatefulAction<_Counter, _Counter>> get actions => [
        action('increment',
            run: (sut, _) => sut.value++,
            update: (model, _) => model.value++,
            postcondition: (model, sut, _, __) =>
                expect(sut.value, model.value)),
      ];

  @override
  List<Invariant<_Counter, _Counter>> get properties => [
        Invariant(
            'values match', (model, sut) => expect(sut.value, model.value)),
      ];
}

void main() {
  test('Action is the other library\'s, with no ambiguity', () {
    // With package:sheriff/flutter.dart exporting Action, this line would
    // not compile.
    const flutterAction = Action('activate');
    expect(flutterAction.intent, 'activate');
  });

  test('StatefulAction is sheriff\'s Action', () {
    final List<sheriff.Action<_Counter, _Counter>> actions =
        _CounterBehaviour().actions;
    expect(actions.single.name, 'increment');
  });

  stateful(
      'a behaviour written against flutter.dart runs', _CounterBehaviour());
}
