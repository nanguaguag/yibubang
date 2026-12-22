// 只使用独立的临时数据库。输出本机耗时，不设置跨机时间断言。
import 'dart:async';
import 'dart:io';
import 'package:yibubang/services/cloud_backup_service.dart';
import 'package:yibubang/services/ykb_pull_service.dart';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/db/database_helper.dart';
import 'package:yibubang/db/data_transfer.dart';
import 'package:yibubang/services/ykb_bank_sync_service.dart';
import 'package:yibubang/db/cloud_outbox.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  test('20 万关系投影、队列及同步 CPU 片段', () async {
    // 离线探针位于 docs，使用插件提供的测试内存存储。
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('perf36');
    final prev = await getDatabasesPath();
    await databaseFactory.setDatabasesPath(dir.path);
    addTearDown(() async {
      await UserDBHelper().close();
      await databaseFactory.setDatabasesPath(prev);
      await dir.delete(recursive: true);
    });
    final path = p.join(dir.path, 'synthetic.db');
    final seed = await openDatabase(path, singleInstance: false);
    await YkbBankSyncService.createSchema(seed);
    // 导入前的独立合成数据，仅读取三列映射与 IdentityQuestion。
    await seed.execute(
      "INSERT INTO Identity(id,name) VALUES ('1','synthetic')",
    );
    await seed.execute(
      "WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<100) INSERT INTO Subject(id,name) SELECT i,i FROM n",
    );
    await seed.execute(
      "WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<2000) INSERT INTO Chapter(id,name) SELECT i,i FROM n",
    );
    await seed.execute(
      "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<200000) INSERT INTO Question(id,chapter_id,chapter_parent_id) SELECT i, i/100, i/2000 FROM n",
    );
    await seed.execute(
      "INSERT INTO IdentityQuestion SELECT '1',chapter_parent_id,chapter_id,id FROM Question",
    );
    await seed.close();
    final bank = await openDatabase(
      path,
      readOnly: true,
      singleInstance: false,
    );
    addTearDown(() async {
      if (bank.isOpen) await bank.close();
    });
    final db = await UserDBHelper().database;
    await db.execute(
      "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<50000) INSERT INTO Question(id,status) SELECT i, 1 FROM n",
    );
    int last = 0, gap = 0;
    final w = Stopwatch()..start();
    final timer = Timer.periodic(Duration(milliseconds: 5), (_) {
      final t = w.elapsedMilliseconds;
      if (t - last > gap) gap = t - last;
      last = t;
    });
    addTearDown(timer.cancel);
    Future<void> run(String key, Future<void> Function() work) async {
      await Future.delayed(Duration(milliseconds: 20));
      gap = 0;
      final sw = Stopwatch()..start();
      await work();
      sw.stop();
      await Future.delayed(Duration(milliseconds: 20));
      debugPrint(
        'MEASURE $key elapsed=${sw.elapsedMilliseconds}ms maxTimerGap=${gap}ms',
      );
    }

    for (final i in [1, 2]) {
      await run('projection-$i', () async {
        final op = ensureQuestionCountProjection('test', bankPath: path);
        await Future.delayed(Duration(milliseconds: 10));
        final sw = Stopwatch()..start();
        await db.rawQuery('SELECT 1');
        debugPrint('SELECT1 wait=${sw.elapsedMilliseconds}ms');
        await op;
      });
    }
    await run('baseline-full-prefetch', () async {
      final rows = await bank.query(
        'Question',
        columns: ['id', 'chapter_id', 'chapter_parent_id'],
      );
      final map = <String, ({String chapterId, String parentId})>{};
      for (final r in rows) {
        map[r['id'].toString()] = (
          chapterId: r['chapter_id'].toString(),
          parentId: r['chapter_parent_id'].toString(),
        );
      }
      expect(map.length, 200000);
      debugPrint('MAP ${map.length}');
    });
    final records = [
      for (var i = 1; i <= 500; i++) {'question_id': '$i'},
    ];
    await run('metadata-500', () async {
      final map = await YkbPullService.loadQuestionMetadata(bank, records);
      expect(map, hasLength(500));
    });
    await CloudOutbox.bind(db, 'test');
    final chunk = await CloudOutbox.page(
      db,
      'test',
      0,
      await CloudOutbox.upperBound(db, 'test'),
      limit: 500,
    );
    expect(chunk, hasLength(500));
    await run('mutation-${chunk.length}', () async {
      final page = await CloudOutbox.mutationPage(
        db,
        'test',
        0,
        chunk.last['seq'] as int,
      );
      expect(page, hasLength(chunk.length));
    });
    final ids = chunk.map((e) => e['seq'] as int).toList();
    await run('ack-${ids.length}', () async {
      await db.transaction(
        (tx) => CloudOutbox.acknowledge(tx, 'test', ids, ids),
      );
    });
    await run('merge-500', () async {
      await CloudOutbox.mergePageBatched(db, 'test', {
        'pull_questions': [
          for (var i = 1; i <= 500; i++) {'id': '$i', 'status': 2},
        ],
        'pull_activities': [],
        'next_cursor': 500,
        'high_watermark': 500,
        'has_more': false,
      }, 0);
      expect(await CloudOutbox.pullCursor(db, 'test'), 500);
    });
    await bank.close();

    final data = Uint8List(100 * 1024 * 1024);
    for (int i = 0; i < data.length; i++) {
      data[i] = i % 251;
    }
    for (final i in [1, 2]) {
      await run('baseline-SHA100-$i', () async {
        expect(sha256.convert(data).toString(), hasLength(64));
      });
      await run('baseline-GZip100-$i', () async {
        expect(GZipEncoder().encode(data), isNotEmpty);
      });
    }
    final snapshot = await File(
      p.join(dir.path, 'sample.bin'),
    ).writeAsBytes(data);
    await run('snapshot-100MiB', () async {
      final (checksum, size, bytes) = await encodeSnapshotFile(snapshot.path);
      expect(checksum, hasLength(64));
      expect(size, data.length);
      expect(bytes, isNotEmpty);
    });
  }, timeout: const Timeout(Duration(minutes: 3)));
}
