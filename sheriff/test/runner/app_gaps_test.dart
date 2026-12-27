// What the connect migration (P8) found missing: how often each stateful
// action ran and how its steps came out, the failing explicit example in the record, and
// generators for money, calendar days and non-ASCII digits.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:json_schema/json_schema.dart';
import 'package:sheriff/sheriff.dart';
import 'package:sheriff/src/platform/overrides.dart';
import 'package:sheriff/src/runner/runner.dart';
import 'package:sheriff/src/stateful/stateful.dart';
import 'package:test/test.dart';

final _schema = JsonSchema.create(
  jsonDecode(File('doc/schema/record-1.schema.json').readAsStringSync())
      as Object,
);

const _json = SheriffOverrides(reportJson: true);

void main() {
  group('outcomes', () {
    test(
        'a covered outcome that never comes out fails the run with a health '
        'check', () async {
      await expectLater(
        runStateful(
          description: 'submit',
          behaviour: _Submit(accepts: false, cover: {'accepted': 5}),
          settings: const Settings(seed: 1, runs: 50),
          overrides: const SheriffOverrides(),
        ),
        throwsA(isA<HealthCheckFailure>().having(
          (e) => e.message,
          'message',
          allOf(
            matches(RegExp(r"^action\('submit'\) came out 'accepted' at 0 "
                r"of [\d,]+ steps, and needs [\d,]+ \(cover: "
                r"\{'accepted': 5\}\)\.\n")),
            contains("action('prepare', run: (sut, _) => ..."),
          ),
        )),
      );
      await runStateful(
        description: 'submit',
        behaviour: _Submit(accepts: true, cover: {'accepted': 5}),
        settings: const Settings(seed: 1, runs: 50),
        overrides: const SheriffOverrides(),
      );
    });

    test('the record counts each outcome and each cover', () async {
      final record = await _record(() => runStateful(
            description: 'submit',
            behaviour: _Submit(accepts: true, cover: {'accepted': 5}),
            settings: const Settings(seed: 1, runs: 20, maxSteps: 10),
            overrides: _json,
          ));
      _expectValid(record);
      final submit =
          ((record['statistics']! as Map)['actions']! as Map)['submit']! as Map;
      final ran = submit['ran']! as int;
      expect(submit['outcomes'], {'accepted': ran});
      expect(submit['cover'], [
        {'outcome': 'accepted', 'percent': 5, 'steps': ran, 'met': true},
      ]);
    });

    test(
        'an action whose every step had one outcome is a warning in the '
        'record and the verbose output, and the property passes', () async {
      final record = await _record(() => runStateful(
            description: 'submit',
            behaviour: _Submit(accepts: false, outcome: true),
            settings: const Settings(seed: 1, runs: 20, maxSteps: 10),
            overrides: _json,
          ));
      _expectValid(record);
      expect(record['status'], 'passed');
      final statistics = record['statistics']! as Map;
      final submit = (statistics['actions']! as Map)['submit']! as Map;
      expect(submit['outcomes'], {'refused': submit['ran']});
      expect(statistics['warnings'], [
        matches(RegExp(r"^action\('submit'\) came out 'refused' at all "
            r'[\d,]+ steps that ran it\. If it can come out another way')),
      ]);

      final lines = await _lines(() => runStateful(
            description: 'submit',
            behaviour: _Submit(accepts: false, outcome: true),
            settings: const Settings(
              seed: 1,
              runs: 20,
              maxSteps: 10,
              verbosity: Verbosity.verbose,
            ),
            overrides: const SheriffOverrides(),
          ));
      expect(
        lines,
        containsAll([
          matches(RegExp(r'^  action submit: ran [\d,]+ times, disabled at '
              r'[\d,]+ steps: refused [\d,]+$')),
          startsWith("  warning: action('submit') came out 'refused'"),
        ]),
      );
    });

    test('a passing run that never needed a warning has none', () async {
      final record = await _record(() => runStateful(
            description: 'submit',
            behaviour: _Submit(accepts: true),
            settings: const Settings(seed: 1, runs: 20, maxSteps: 10),
            overrides: _json,
          ));
      expect(record['statistics'], isNot(contains('warnings')));
    });

    test('an outcome that throws fails at its step', () async {
      try {
        await runStateful(
          description: 'submit',
          behaviour: _Submit(accepts: true, outcomeThrows: true),
          settings: const Settings(seed: 1, runs: 20),
          overrides: const SheriffOverrides(),
        );
        fail('expected a failure');
      } on PropertyFailure catch (e) {
        expect(e.message, contains('outcome of submit threw at step 2'));
      }
    });

    test('cover without an outcome, or with a bad percentage, is misuse', () {
      expect(
        () => action<int, int, Object?, Object?>('submit',
            run: (sut, _) => null, cover: {'accepted': 5}),
        throwsA(isA<ArgumentError>().having(
          (e) => e.message,
          'message',
          contains("action('submit') asks to cover outcomes accepted, and "
              'has no outcome to name them.'),
        )),
      );
      for (final percent in [0.0, -1.0, 101.0, double.nan]) {
        expect(
          () => action<int, int, Object?, Object?>('submit',
              run: (sut, _) => null,
              outcome: (model, sut, _, result) => 'accepted',
              cover: {'accepted': percent}),
          throwsArgumentError,
          reason: '$percent',
        );
      }
    });
  });

  group('a postcondition', () {
    test(
        'gets the system under test as the step left it, before the '
        'invariants run', () async {
      final seen = <String>[];
      await runStateful(
        description: 'submit',
        behaviour: _Submit(accepts: true, seen: seen),
        settings: const Settings(seed: 1, runs: 5, maxSteps: 5),
        overrides: const SheriffOverrides(),
      );
      expect(seen, isNotEmpty);
      expect(seen.every((s) => s == 'postcondition saw the fill'), isTrue);
    });
  });

  group('a typed result', () {
    test(
        'a run that returns a record, or is async, hands the postcondition '
        "its type, so it can check the state before the step", () async {
      final checked = <String>[];
      await runStateful(
        description: 'count',
        behaviour: _Count(checked),
        settings: const Settings(seed: 1, runs: 10, maxSteps: 10),
        overrides: const SheriffOverrides(),
      );
      expect(checked, containsAll(['add', 'read']));
    });
  });

  group('action counts', () {
    test(
        'the record says how often each action ran, and how often it was '
        'disabled', () async {
      final record = await _record(() => runStateful(
            description: 'submit',
            behaviour: _Submit(accepts: true),
            settings: const Settings(seed: 1, runs: 20, maxSteps: 10),
            overrides: _json,
          ));
      _expectValid(record);
      final actions = (record['statistics']! as Map)['actions']! as Map;
      expect(actions.keys, unorderedEquals(['fill', 'submit']));
      final fill = actions['fill'] as Map;
      final submit = actions['submit'] as Map;
      expect(fill['ran']! as int, greaterThan(0));
      expect(submit['ran']! as int, greaterThan(0));
      // submit is disabled until fill runs.
      expect(submit['disabled']! as int, greaterThan(0));
      expect(fill['disabled'], 0);
      // fill is enabled at every random step; submit only after a fill.
      expect(fill['enabled'], 200);
      expect(submit['enabled']! as int, lessThan(200));
      expect(fill, isNot(contains('outcomes')));
      expect((fill['ran']! as int) + (submit['ran']! as int), 200);
    });

    test('a verbose run prints them after the wording', () async {
      final lines = await _lines(() => runStateful(
            description: 'submit',
            behaviour: _Submit(accepts: true),
            settings: const Settings(
              seed: 1,
              runs: 20,
              maxSteps: 10,
              verbosity: Verbosity.verbose,
            ),
            overrides: const SheriffOverrides(),
          ));
      expect(lines, contains(matches(r'^  action fill: ran [\d,]+ times$')));
      expect(
        lines,
        contains(matches(
          r'^  action submit: ran [\d,]+ times, disabled at [\d,]+ steps$',
        )),
      );
    });

    test('a property other than stateful has none', () async {
      final record = await _record(() => runProperty(
            description: 'p',
            declarer: 'property',
            body: (t) => t.draw(integers(), label: 'n'),
            settings: const Settings(seed: 1, runs: 5),
            overrides: _json,
          ));
      expect(record['statistics'], isNot(contains('actions')));
    });
  });

  group('a failing explicit example', () {
    test('is named in the record by its index', () async {
      final record = await _record(() => runProperty(
            description: 'p',
            declarer: 'property',
            examples: [
              {'n': 1},
              {'n': 5000},
              {'n': 2},
            ],
            body: (t) {
              final n = t.draw(integers(), label: 'n');
              if (n > 100) throw StateError('too big');
            },
            settings: const Settings(seed: 1),
            overrides: _json,
          ));
      _expectValid(record);
      final failure = record['failure']! as Map;
      expect(failure['example'], {'index': 1, 'count': 3});
      expect(failure['counterexample'], [
        {'label': 'n', 'value': '5000'},
      ]);
      expect(failure['reproduce'], isNull);
    });
  });

  group('decimals', () {
    test(
        'draws decimals with scale digits after the point, within the '
        'bounds', () async {
      final seen = <double>[];
      await _run((t) => seen.add(t.draw(decimals(min: -5, max: 10000))));
      for (final v in seen) {
        expect(v, inInclusiveRange(-5, 10000));
        expect(double.parse(v.toStringAsFixed(2)), v);
        expect((v * 100).round() / 100, v);
      }
      final scale3 = <double>[];
      await _run(
        (t) => scale3.add(t.draw(decimals(scale: 3, min: 0.001, max: 0.009))),
      );
      for (final v in scale3) {
        expect(v, inInclusiveRange(0.001, 0.009));
        expect(double.parse(v.toStringAsFixed(3)), v);
      }
      final whole = <double>[];
      await _run((t) => whole.add(t.draw(decimals(scale: 0, max: 3))));
      expect(whole.every((v) => v == v.roundToDouble() && v <= 3), isTrue);
    });

    test('shrinks toward zero a unit at a time', () async {
      final failure = await _fails((t) {
        final amount = t.draw(decimals(min: 0, max: 1000), label: 'amount');
        expect(amount, lessThan(12.34));
      });
      expect(failure.message, contains('amount = 12.34'));
    });

    test('finds the float-cents bug', () async {
      final failure = await _fails((t) {
        final amount = t.draw(decimals(min: 0, max: 100), label: 'amount');
        expect((amount * 100).floor(), (amount * 100).round());
      });
      expect(failure.message, contains('amount = '));
    });

    test(
        'rejects a scale outside 0 to 15, swapped bounds, and bounds with '
        'nothing between them', () {
      for (final (call, fix) in [
        (() => decimals(scale: 16), 'decimals(scale: 2)'),
        (() => decimals(min: 2, max: 1), 'decimals(min: 1, max: 2)'),
        (
          () => decimals(min: 0.001, max: 0.009),
          'decimals(scale: 2, min: 0.001, max: 0.01)',
        ),
        (() => decimals(max: 1e20), 'decimals(scale: 2, min: '),
      ]) {
        expect(
          call,
          throwsA(isA<ArgumentError>()
              .having((e) => '${e.message}', 'message', contains(fix))),
        );
      }
    });

    test('names its bounds', () {
      expect(decimals().bounds, 'decimals(scale: 2)');
      expect(
          decimals(min: 0, max: 100).bounds, 'decimals(scale: 2) 0.00–100.00');
    });
  });

  group('dates', () {
    test('draws the start of a local calendar day, within the bounds',
        () async {
      final seen = <DateTime>[];
      final min = DateTime(2024, 2, 27, 18);
      final max = DateTime(2024, 3, 2, 1);
      await _run((t) => seen.add(t.draw(dates(min: min, max: max))));
      for (final d in seen) {
        expect(d.isUtc, isFalse);
        expect(d, DateTime(d.year, d.month, d.day));
        final day = DateTime.utc(d.year, d.month, d.day);
        expect(day.isBefore(DateTime.utc(2024, 2, 27)), isFalse);
        expect(day.isAfter(DateTime.utc(2024, 3, 2)), isFalse);
      }
      expect(seen.map((d) => d.day), contains(29));
    });

    test('in UTC with utc: true', () async {
      final seen = <DateTime>[];
      await _run((t) => seen.add(t.draw(dates(utc: true))));
      for (final d in seen) {
        expect(d.isUtc, isTrue);
        expect(d, DateTime.utc(d.year, d.month, d.day));
      }
    });

    test('shrinks toward 2000-01-01', () async {
      final failure = await _fails((t) {
        final day = t.draw(dates(utc: true), label: 'day');
        expect(day.year, lessThan(2010));
      });
      expect(failure.message, contains('day = 2010-01-01 00:00:00.000Z'));
    });

    test('rejects a min on a later day than max', () {
      expect(
        () => dates(min: DateTime(2024, 3, 2), max: DateTime(2024, 3, 1, 23)),
        throwsA(isA<ArgumentError>().having(
          (e) => '${e.message}',
          'message',
          contains(
              'dates(min: DateTime(2024, 3, 1), max: DateTime(2024, 3, 2))'),
        )),
      );
    });
  });

  group('digit alphabets', () {
    test('cover the Arabic-Indic and Persian digits', () async {
      expect(Alphabet.arabicIndicDigits.runes,
          [for (var c = 0x0660; c <= 0x0669; c++) c]);
      expect(Alphabet.persianDigits.runes,
          [for (var c = 0x06F0; c <= 0x06F9; c++) c]);
      final seen = <String>[];
      await _run((t) => seen.add(
          t.draw(strings(alphabet: Alphabet.arabicIndicDigits, minLength: 1))));
      expect(
        seen.every((s) => s.runes.every((c) => c >= 0x0660 && c <= 0x0669)),
        isTrue,
      );
      expect(int.tryParse(Alphabet.arabicIndicDigits), isNull);
    });
  });
}

/// Submits a form that `fill` must fill first; a submit is accepted only
/// when [accepts]. With [outcome] or [cover], submit names its outcome,
/// `accepted` or `refused`.
final class _Submit extends Behaviour<List<String>, List<String>> {
  _Submit({
    required this.accepts,
    this.seen,
    this.cover = const {},
    bool outcome = false,
    this.outcomeThrows = false,
  }) : outcome = outcome || cover.isNotEmpty || outcomeThrows;

  final bool accepts;

  /// When given, fill's postcondition says here what it saw in the SUT.
  final List<String>? seen;

  final Map<String, double> cover;
  final bool outcome;
  final bool outcomeThrows;

  @override
  Harness<List<String>> get harness => Harness(create: () => <String>[]);

  @override
  List<String> initial() => [];

  @override
  List<Action<List<String>, List<String>>> get actions => [
        action('fill',
            run: (sut, _) => sut.add('filled'),
            update: (model, _) => model.add('filled'),
            postcondition: (model, sut, _, result) {
              expect(sut, model);
              seen?.add('postcondition saw the fill');
            }),
        action('submit',
            precondition: (model) => model.isNotEmpty,
            run: (sut, _) => accepts,
            // A closure inside `? :` is typed before R is inferred, so it
            // names the result's type itself.
            outcome: outcome
                ? (model, sut, _, bool accepted) {
                    if (outcomeThrows) throw StateError('no outcome');
                    return accepted ? 'accepted' : 'refused';
                  }
                : null,
            cover: cover),
      ];

  @override
  List<Invariant<List<String>, List<String>>> get properties => [];
}

/// A counter whose `add` returns the count before and after the step, and
/// whose `read` is async.
final class _Count extends Behaviour<List<int>, List<int>> {
  _Count(this.checked);

  final List<String> checked;

  @override
  Harness<List<int>> get harness => Harness(create: () => <int>[]);

  @override
  List<int> initial() => [];

  @override
  List<Action<List<int>, List<int>>> get actions => [
        action('add',
            run: (sut, _) {
              final before = sut.length;
              sut.add(1);
              return (before: before, after: sut.length);
            },
            update: (model, _) => model.add(1),
            postcondition: (model, sut, _, result) {
              // No casts: result is ({int after, int before}).
              final int before = result.before;
              expect(result.after, before + 1);
              checked.add('add');
            }),
        action('read', run: (sut, _) async {
          await Future<void>.value();
          return sut.length;
        }, postcondition: (model, sut, _, length) {
          final int count = length;
          expect(count, model.length);
          checked.add('read');
        }),
      ];

  @override
  List<Invariant<List<int>, List<int>>> get properties => [];
}

Future<void> _run(void Function(TestCase t) body) => runProperty(
      description: 'p',
      declarer: 'property',
      body: body,
      settings: const Settings(seed: 1, runs: 200),
      overrides: const SheriffOverrides(),
    );

Future<PropertyFailure> _fails(void Function(TestCase t) body) async {
  try {
    await runProperty(
      description: 'p',
      declarer: 'property',
      body: body,
      settings: const Settings(seed: 1, runs: 500),
      overrides: const SheriffOverrides(),
    );
  } on PropertyFailure catch (e) {
    return e;
  }
  fail('the property passed');
}

Future<List<String>> _lines(Future<void> Function() body) async {
  final lines = <String>[];
  await runZoned(
    () async {
      try {
        await body();
      } on PropertyFailure {
        // The record was printed before the throw.
      }
    },
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => lines.add(line),
    ),
  );
  return lines;
}

Future<Map<String, Object?>> _record(Future<void> Function() body) async {
  final lines = await _lines(body);
  final line = lines.singleWhere((l) => l.startsWith('SHERIFF/1 '));
  return jsonDecode(line.substring('SHERIFF/1 '.length))
      as Map<String, Object?>;
}

void _expectValid(Map<String, Object?> record) {
  final result = _schema.validate(record);
  expect(result.isValid, isTrue, reason: result.errors.join('\n'));
}
