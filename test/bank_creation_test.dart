import 'dart:io';
import 'package:path/path.dart' as p;

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:archive/archive.dart';
import 'package:yibubang/models/question_bank.dart';
import 'package:yibubang/services/bank_export_service.dart';
import 'package:yibubang/models/bank_progress.dart';
import 'package:yibubang/services/bank_creation_service.dart';
import 'package:yibubang/services/ykb_bank_sync_service.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory directory;
  final roots = BankIdentityNode.parse([{
    'identity_id': '20101', 'title': '期末', 'children': [{
      'identity_id': '201010', 'title': '大一', 'children': [{
        'identity_id': '2010101', 'title': '章节', 'category': 'chapter',
      }],
    }, {'identity_id': '201011', 'title': '大二', 'category': 'chapter'}],
  }]);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('bank-create-test-');
  });
  tearDown(() => directory.delete(recursive: true));

  BankCreationService service({bool restricted = false}) => BankCreationService(
    request: (_, params) async => {'code': '200', 'data': [{
      'chapter_id': '37', 'title': '解剖', 'children': [{
        'chapter_id': '37000', 'title': '基础', 'count': 1,
      }],
    }]},
    fetchChapter: (entry, chapter) async => restricted
      ? const YkbChapterFetchResult(code: '203', message: '无权限')
      : const YkbChapterFetchResult(code: '200', message: '', questions: [{
          'id': 123, 'title': '共享题', 'user_answer': 'B', 'cut_question': '1',
        }]),
  );

  test('完整刷新按目录和章节预算续传，发布前移除私有进度', () async {
    final prev = await getDatabasesPath();
    await databaseFactory.setDatabasesPath(directory.path);
    addTearDown(() => databaseFactory.setDatabasesPath(prev));
    final base = service();
    var catalog = 0, chapters = 0;
    final creator = BankCreationService(
      request: (url, params) {
        catalog++;
        return base.request(url, params);
      },
      fetchChapter: (entry, id) {
        chapters++;
        return base.fetchChapter(entry, id);
      },
    );
    Future<File> run() async {
      final window = await BankRefreshWindow.open(
        bankId: 'custom',
        scope: 'owner-version',
        chapterLimit: 1,
        requestLimit: 2,
      );
      return creator.build(
        root: roots.single,
        bankId: 'custom',
        name: '期末',
        version: '1.0.0',
        directory: window.directory,
        refresh: window,
      );
    }

    for (var i = 0; i < 3; i++) {
      await expectLater(run(), throwsA(isA<BankRefreshPaused>()));
    }
    final file = await run();
    expect(catalog, 2);
    expect(chapters, 2);
    final db = await openDatabase(file.path, readOnly: true);
    expect(await db.query('IdentityQuestion'), hasLength(2));
    expect(
      await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE name='RefreshProgress'",
      ),
      isEmpty,
    );
    await db.close();
  });

  test('自建库续传不跨账号，损坏的标记不会沿用旧缓存', () async {
    final prev = await getDatabasesPath();
    await databaseFactory.setDatabasesPath(directory.path);
    addTearDown(() => databaseFactory.setDatabasesPath(prev));
    Future<BankRefreshWindow> open(String scope) => BankRefreshWindow.open(
      bankId: 'custom',
      scope: scope,
      chapterLimit: 1,
      requestLimit: 2,
    );
    final initial = await open('owner-one');
    final cache = File(p.join(initial.directory.path, 'entry-0.json'));
    await cache.writeAsString('[]');
    await open('owner-one');
    expect(await cache.exists(), isTrue);
    await open('owner-two');
    expect(await cache.exists(), isFalse);
    await cache.writeAsString('[]');
    await File(p.join(initial.directory.path, 'scope')).writeAsBytes([255]);
    await open('owner-two');
    expect(await cache.exists(), isFalse);
  });

  test('deep identities retain leaf relations and deduplicate shared questions', () async {
    final progress = <BankProgress>[];
    final file = await service().build(root: roots.single, bankId: 'custom', name: '期末', version: '1.0.0', directory: directory, onProgress: progress.add);
    final db = await openDatabase(file.path, readOnly: true);
    expect((await db.query('Identity')).length, 4);
    expect((await db.query('Question')).length, 1);
    expect((await db.query('IdentityQuestion')).map((r) => r['identity_id']).toSet(), {'2010101', '201011'});
    final meta = (await db.query('BankMeta')).single;
    expect(meta['question_count'], 1);
    expect(meta['relation_count'], 2);
    expect(meta['generated_at'] as int, lessThan(100000000000));
    expect((await db.query('Question')).single['user_answer'], '');
    expect((await db.query('Question')).single['cut_question'], '0');
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    expect(progress.last.completed, 2);
    expect(roots.single.selectedRoots({'20101', '201010'}), [roots.single]);
    await db.close();
  });

  test('restricted and cancelled creation do not leave an installable artifact', () async {
    await expectLater(service(restricted: true).build(root: roots.single, bankId: 'custom', name: '期末', version: '1.0.0', directory: directory), throwsStateError);
    expect(await directory.list().toList(), isEmpty);
    final cancellation = BankTaskCancellation()..cancelled = true;
    await expectLater(service().build(root: roots.single, bankId: 'custom', name: '期末', version: '1.0.0', directory: directory, cancellation: cancellation), throwsA(isA<BankTaskCancelled>()));
    expect(await directory.list().toList(), isEmpty);
  });

  test('export produces a validated single bank ZIP without changing source', () async {
    final file = await service().build(root: roots.single, bankId: 'custom', name: '期末', version: '1.0.0', directory: directory);
    final db = await openDatabase(file.path);
    await db.update('Question', {'user_answer': 'B', 'cut_question': '1'});
    await db.close();
    final sourceBytes = await file.readAsBytes();
    final bank = QuestionBank.fromMap({'bank_id': 'custom', 'name': '期末', 'version': '1.0.0', 'local_path': file.path});
    final exportDirectory = await directory.createTemp('export-');
    final output = await BankExportService.prepare(bank, exportDirectory);
    final exported = await openDatabase(output.path, readOnly: true);
    expect((await exported.query('Question')).single['user_answer'], '');
    expect((await exported.query('Question')).single['cut_question'], '0');
    expect((await exported.query('IdentityQuestion')).length, 2);
    await exported.close();
    final zip = await BankExportService.zip(output, exportDirectory);
    final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
    expect(archive.files.map((f) => f.name), ['custom.sqlite', 'manifest.json']);
    expect(await file.readAsBytes(), sourceBytes);
  });

  test('legacy export derives one standard root bank and keeps leaf relationships', () async {
    final file = await service().build(root: roots.single, bankId: 'custom', name: '期末', version: '1.0.0', directory: directory);
    final bank = QuestionBank.fromMap({'bank_id': 'legacy_combined', 'name': '合并库', 'local_path': file.path});
    final exportDirectory = await directory.createTemp('export-');
    final output = await BankExportService.prepare(bank, exportDirectory, rootId: '201010');
    final db = await openDatabase(output.path, readOnly: true);
    expect((await db.query('BankMeta')).single['bank_id'], 'legacy_201010');
    expect((await db.query('Identity')).length, 2);
    expect((await db.query('IdentityQuestion')).single['identity_id'], '2010101');
    expect((await db.query('BankMeta')).single['question_count'], 1);
    await db.close();
  });

  test('export refuses live databases, aliases and new files beneath linked database directories', () async {
    final dbDirectory = Directory(p.join(directory.path, 'databases'));
    await dbDirectory.create();
    final source = File(p.join(dbDirectory.path, 'user_data.sqlite'));
    await source.writeAsString('protected');
    final targets = [source.path, p.join(dbDirectory.path, 'new.sqlite')];
    // Windows link creation can require privileges unavailable on CI runners.
    if (!Platform.isWindows) {
      final alias = Link(p.join(directory.path, 'alias.sqlite'));
      await alias.create(source.path);
      final linkedDirectory = Link(p.join(directory.path, 'linked'));
      await linkedDirectory.create(dbDirectory.path);
      targets.addAll([alias.path, p.join(linkedDirectory.path, 'new.sqlite')]);
    }
    for (final target in targets) {
      await expectLater(BankExportService.validateDestination(target,
        protectedPaths: [source.path], databaseDirectory: dbDirectory.path), throwsStateError);
    }
    await BankExportService.validateDestination(p.join(directory.path, 'export.sqlite'),
      protectedPaths: [source.path], databaseDirectory: dbDirectory.path);
    expect(await source.readAsString(), 'protected');
  });
}
