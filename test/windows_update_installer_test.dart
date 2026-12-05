import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:yibubang/services/windows_update_installer.dart';

const _bundlePaths = ['flutter_windows.dll', 'data/icudtl.dat', 'data/app.so'];
final _url = Uri.https('example.test', '/windows.zip');

List<int> _archive(List<int> exe, {String? extra}) {
  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
  add('bundle/yibubang.exe', exe);
  for (final file in _bundlePaths) {
    add('bundle/$file', [42]);
  }
  add('bundle/data/flutter_assets/assets/default-theme.json', [42]);
  add('bundle/data/flutter_assets/assets/unchanged.bin', [9]);
  if (extra != null) add(extra, [5]);
  return ZipEncoder().encode(archive)!;
}

Future<Directory> _installRoot(Directory scratch, List<int> exe) async {
  final root = Directory(p.join(scratch.path, '医不帮 portable'));
  for (final file in ['yibubang.exe', ..._bundlePaths]) {
    final path = File(p.join(root.path, file));
    await path.parent.create(recursive: true);
    await path.writeAsBytes(file == 'yibubang.exe' ? exe : [1]);
  }
  return root;
}

void main() {
  test('release metadata requires a digest for the requested asset', () async {
    final release = Uri.https(
      'github.com',
      '/owner/repo/releases/download/v2.2.6/yibubang-v2.2.6-windows-x64.zip',
    );
    final installer = WindowsUpdateInstaller(
      client: MockClient((request) async {
        expect(
          request.url,
          Uri.https('api.github.com', '/repos/owner/repo/releases/tags/v2.2.6'),
        );
        return http.Response(
          jsonEncode({
            'assets': [
              {'browser_download_url': release.toString()},
              {
                'browser_download_url': '$release.other',
                'digest': 'sha256:${'0' * 64}',
              },
            ],
          }),
          200,
        );
      }),
      launcher: (_, _, _) async => fail('Missing digest must stop the update'),
    );
    await expectLater(
      installer.installRelease(release, downloadUri: _url),
      throwsFormatException,
    );
  });

  test('wrong hash and unsafe ZIP never start the updater', () async {
    final scratch = await Directory.systemTemp.createTemp(
      'yibubang-update-test-',
    );
    addTearDown(() => scratch.delete(recursive: true));
    final root = await _installRoot(scratch, [1]);
    for (final extra in [
      null,
      'bundle/data/../user.db',
      'bundle/data/a:stream',
      'bundle/data/user_data.sqlite',
      'bundle/.dart_tool/sqflite_common_ffi/databases/user_data.sqlite',
      'bundle/data/QuestionBank/manifest.json',
      'bundle/data/user_bank.sqlite',
    ]) {
      final bytes = _archive([2], extra: extra);
      await expectLater(
        WindowsUpdateInstaller(
          client: MockClient((_) async => http.Response.bytes(bytes, 200)),
          launcher: (_, _, _) async =>
              fail('An unverified package was launched'),
        ).install(
          _url,
          sha256: extra == null ? '0' * 64 : sha256.convert(bytes).toString(),
          installDirectory: root,
        ),
        throwsA(isA<WindowsUpdateInstallException>()),
      );
    }
    expect(await File(p.join(root.path, 'yibubang.exe')).readAsBytes(), [1]);
    expect(scratch.listSync(), hasLength(1));
  });

  test(
    'Windows helper swaps the bundle and rolls back on startup failure',
    () async {
      final scratch = await Directory.systemTemp.createTemp(
        'yibubang-update-e2e-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final compiler = p.join(
        Platform.environment['SystemRoot']!,
        'Microsoft.NET',
        'Framework64',
        'v4.0.30319',
        'csc.exe',
      );

      Future<List<int>> executable(String name, String body) async {
        final source = File(p.join(scratch.path, '$name.cs'));
        await source.writeAsString('class App { static int Main() { $body } }');
        final output = p.join(scratch.path, '$name.exe');
        final result = await Process.run(compiler, [
          '/nologo',
          '/target:winexe',
          '/out:$output',
          source.path,
        ]);
        expect(result.exitCode, 0, reason: result.stdout.toString());
        return File(output).readAsBytes();
      }

      final old = await executable('old', 'return 0;');
      final broken = await executable('broken', 'return 7;');
      final healthy = await executable('new', '''
System.IO.File.WriteAllText("started.txt", "new");
System.Threading.Thread.Sleep(6500);
return 0;
''');
      final root = await _installRoot(scratch, old);
      final runDirectory = Directory(p.join(root.path, 'profile', 'session'));
      await runDirectory.create(recursive: true);
      final database = File(
        p.join(
          runDirectory.path,
          '.dart_tool',
          'sqflite_common_ffi',
          'databases',
          'user_data.sqlite',
        ),
      );
      await database.parent.create(recursive: true);
      await database.writeAsString('existing progress');
      final nestedUserFile = File(
        p.join(root.path, 'data', 'flutter_assets', 'assets', 'custom.json'),
      );
      await nestedUserFile.parent.create(recursive: true);
      await nestedUserFile.writeAsString('custom settings');
      final bundledFile = File(
        p.join(
          root.path,
          'data',
          'flutter_assets',
          'assets',
          'default-theme.json',
        ),
      );
      await bundledFile.parent.create(recursive: true);
      await bundledFile.writeAsBytes([1]);
      final unchangedFile = File(
        p.join(root.path, 'data', 'flutter_assets', 'assets', 'unchanged.bin'),
      );
      await unchangedFile.writeAsBytes([9]);
      final unchangedTimestamp = DateTime(2001, 2, 3, 4, 5, 6);
      await unchangedFile.setLastModified(unchangedTimestamp);
      final unknown = File(p.join(root.path, 'my-notes.txt'));
      await unknown.writeAsString('notes');

      Future<int> update(List<int> exe) async {
        final bytes = _archive(exe);
        late Process helper;
        await WindowsUpdateInstaller(
          client: MockClient((_) async => http.Response.bytes(bytes, 200)),
          launcher: (executable, args, work) async {
            helper = await Process.start(
              executable,
              args,
              workingDirectory: work.parent.path,
            );
            helper.stdout.drain<void>();
            helper.stderr.drain<void>();
          },
        ).install(
          _url,
          sha256: sha256.convert(bytes).toString(),
          expectedSize: bytes.length,
          installDirectory: root,
          processId: -1,
          workingDirectory: runDirectory.path,
        );
        return helper.exitCode;
      }

      expect(await update(broken), 1);
      final exe = File(p.join(root.path, 'yibubang.exe'));
      expect(await exe.readAsBytes(), old);
      expect(await database.readAsString(), 'existing progress');
      expect(await nestedUserFile.readAsString(), 'custom settings');
      expect(await bundledFile.readAsBytes(), [1]);
      expect(await unchangedFile.lastModified(), unchangedTimestamp);
      expect(await unknown.readAsString(), 'notes');
      expect(
        File(p.join(root.path, 'windows-update-error.txt')).existsSync(),
        isTrue,
      );

      final updateError = File(p.join(root.path, 'windows-update-error.txt'));
      if (await updateError.exists()) await updateError.delete();
      final healthyExitCode = await update(healthy);
      expect(
        healthyExitCode,
        0,
        reason: await updateError.exists()
            ? await updateError.readAsString()
            : 'Updater exited without creating its failure report.',
      );
      expect(await exe.readAsBytes(), healthy);
      expect(await database.readAsString(), 'existing progress');
      expect(await nestedUserFile.readAsString(), 'custom settings');
      expect(await bundledFile.readAsBytes(), [42]);
      expect(await unchangedFile.lastModified(), unchangedTimestamp);
      expect(await unknown.readAsString(), 'notes');
      expect(
        File(p.join(runDirectory.path, 'started.txt')).readAsStringSync(),
        'new',
      );
      // Wait for the scratch executable to exit before removing the fixture.
      await Future<void>.delayed(const Duration(seconds: 2));
    },
    skip:
        !Platform.isWindows ||
        !File(
          p.join(
            Platform.environment['SystemRoot'] ?? '',
            'Microsoft.NET',
            'Framework64',
            'v4.0.30319',
            'csc.exe',
          ),
        ).existsSync(),
  );
}
