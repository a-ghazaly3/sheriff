import 'dart:io';

import 'package:deputy/src/host.dart';
import 'package:deputy/src/prove/lean.dart';
import 'package:deputy/src/prove/project.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'lean_support.dart';

void main() {
  late Directory package;
  late ProofsProject project;

  setUp(() {
    package = Directory.systemTemp.createTempSync('deputy_proofs_');
    project = ProofsProject(package.path);
  });
  tearDown(() => package.deleteSync(recursive: true));

  group('snapshot and restore', () {
    test('put back what deputy wrote, and delete what it added', () {
      project.write({'Generated/Theorems.lean': 'old\n'});
      final saved = project.snapshot();
      project.write({
        'Generated/Theorems.lean': 'new\n',
        'Generated/Types.lean': 'types\n',
      });
      File(p.join(project.root, 'Models', 'M.lean')).writeAsStringSync('m');

      project.restore(saved);
      expect(
        File(
          p.join(project.root, 'Generated', 'Theorems.lean'),
        ).readAsStringSync(),
        'old\n',
      );
      expect(
        File(p.join(project.root, 'Generated', 'Types.lean')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(project.root, 'Models', 'M.lean')).existsSync(),
        isTrue,
        reason: 'agent files are not deputy\'s to put back',
      );
    });
  });

  group('treeHash', () {
    test('changes with a file\'s content or path, and is stable', () {
      final dir = p.join(package.path, 'lib');
      final empty = treeHash(dir);
      File(p.join(dir, 'a.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('x');
      final one = treeHash(dir);
      expect(one, isNot(empty));
      expect(treeHash(dir), one);
      File(p.join(dir, 'a.dart')).writeAsStringSync('y');
      expect(treeHash(dir), isNot(one));
      File(p.join(dir, 'a.dart')).renameSync(p.join(dir, 'b.dart'));
      final moved = treeHash(dir);
      File(p.join(dir, 'b.dart')).writeAsStringSync('x');
      expect(treeHash(dir), isNot(one), reason: 'the path counts');
      expect(moved, isNot(one));
    });
  });

  group('ProofsProject.write', () {
    test('writes the fixed files, the generated ones and the agent '
        'directories', () {
      final written = project.write({'Generated/Types.lean': 'x\n'});

      expect(
        written,
        [
          '.gitignore',
          'Gate/Check.lean',
          'Generated/Types.lean',
          'Sheriff/Prelude.lean',
          'lean-toolchain',
          'lakefile.toml',
        ]..sort(),
      );
      expect(
        File(p.join(project.root, 'lean-toolchain')).readAsStringSync(),
        'leanprover/lean4:v4.37.0\n',
      );
      for (final directory in agentDirectories) {
        expect(Directory(p.join(project.root, directory)).existsSync(), isTrue);
      }
    });

    test('leaves files that are already right alone', () {
      project.write({'Generated/Types.lean': 'x\n'});
      File(
        p.join(project.root, 'Sheriff', 'Prelude.lean'),
      ).writeAsStringSync('-- edited\n');

      expect(project.write({'Generated/Types.lean': 'x\n'}), [
        'Sheriff/Prelude.lean',
      ]);
      expect(project.write({'Generated/Types.lean': 'y\n'}), [
        'Generated/Types.lean',
      ]);
    });

    test('lists Lean files outside .lake, and the agent\'s apart', () {
      project.write({});
      for (final path in [
        'Models/Discount.lean',
        'Proofs/A.lean',
        'Stray.lean',
        '.lake/build/x.lean',
      ]) {
        File(p.join(project.root, path))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('');
      }

      expect(project.leanFiles(), [
        'Gate/Check.lean',
        'Models/Discount.lean',
        'Proofs/A.lean',
        'Sheriff/Prelude.lean',
        'Stray.lean',
      ]);
      expect(project.agentFiles(), ['Models/Discount.lean', 'Proofs/A.lean']);
    });
  });

  test(
    'the template builds from an empty .lake, and the gate checker runs',
    () async {
      project.write({'Generated/Theorems.lean': '$generatedHeader\n'});
      final lean = LeanTools(
        processes: const IoProcessRunner(),
        project: project,
      );

      expect(await lean.version(), startsWith('Lake version'));
      final build = await lean.build();
      expect(build.exitCode, 0, reason: '${build.stdout}${build.stderr}');
      final check = await lean.gateCheck('');
      expect(check.exitCode, 0, reason: '${check.stdout}${check.stderr}');
      expect(check.stdout.trim(), isEmpty);
    },
    tags: 'lean',
    skip: leanSkip,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
