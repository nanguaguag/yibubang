import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:yibubang/db/database_helper.dart';
import 'package:yibubang/db/question_bank_manager.dart';
import 'package:yibubang/models/question_bank.dart';
import 'package:yibubang/services/bank_sync_staging.dart';
import 'package:yibubang/repositories/question_bank_repository.dart';
import 'package:yibubang/services/bank_creation_service.dart';
import 'package:yibubang/services/sync_cancellation.dart';
import 'package:yibubang/services/ykb_bank_smart_sync_service.dart';
import 'package:yibubang/services/ykb_bank_sync_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  test('热回滚日志恢复保留已提交章节，并回滚未提交内容与章节日志', () async {
    final dir = await Directory.systemTemp.createTemp('stage-hot-journal-');
    try {
      final archive = ZipDecoder().decodeBytes(
        await File('test/fixtures/bank_hot_journal.zip').readAsBytes(),
      );
      for (final entry in archive.files) {
        await File(
          p.join(dir.path, entry.name),
        ).writeAsBytes(entry.content as List<int>);
      }
      final bank = QuestionBank(
        bankId: 'fixture',
        name: 'fixture',
        description: '',
        version: '1.0.0',
        schemaVersion: 1,
        localPath: p.join(dir.path, 'fixture.sqlite'),
        contentHash: 'fixture-base',
        size: 0,
        enabled: true,
        builtIn: false,
        updateEnabled: false,
        installState: 'installed',
        remoteUrl: null,
        identityId: '38',
        updatedAt: 0,
      );
      final staging = BankSyncStaging(bank, 'fixture-owner');
      await staging.recover();
      expect(staging.states.keys.toSet(), {'r1', 'r3'});
      expect(staging.affectedChapters, {'c1', 'c3'});
      final db = await openDatabase(
        staging.path,
        readOnly: true,
        singleInstance: false,
      );
      try {
        final questions = await db.query(
          'Question',
          where: "id IN ('q1','q2','q3')",
          orderBy: 'id',
        );
        expect(questions[0]['title'], 'committed-1');
        expect(questions[1]['title'], List.filled(128, 'old-').join());
        expect(questions[2]['title'], 'committed-3');
      } finally {
        await db.close();
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });
  for (final scenario in [
    'missing',
    'sql_failure',
    'cancel',
    'corrupt',
    'legacy',
    'empty',
  ]) {
    test('暂存恢复、累计投影与安装原子性 $scenario', () async {
      final dir = await Directory.systemTemp.createTemp('ykb36-fixture-');
      final previous = await getDatabasesPath();
      await databaseFactory.setDatabasesPath(p.join(dir.path, 'db'));
      SharedPreferences.setMockInitialValues({
        'loggedin': true,
        'token': 'fixture',
      });
      final repository = QuestionBankRepository();
      final chapters = [
        for (final id in ['c1', 'c2', 'c3'])
          {
            'chapter_id': id,
            'title': id,
            'count': 1,
            'updated_at': '2099-01-01T00:00:00Z',
          },
      ];
      final file =
          await BankCreationService(
            request: (_, __) async => {
              'code': 200,
              'data': [
                {'chapter_id': 's', 'title': 'subject', 'children': chapters},
              ],
            },
            fetchChapter: (_, id) async => YkbChapterFetchResult(
              code: '200',
              message: '',
              questions: [
                {'id': id, 'title': 'old'},
              ],
            ),
          ).build(
            root: BankIdentityNode({
              'identity_id': '38',
              'title': 'medicine',
            }, []),
            bankId: 'fixture',
            name: 'medicine',
            version: '1.0.0',
            directory: dir,
          );
      final writer = await openDatabase(file.path);
      await writer.update('BankMeta', {'source': 'fixture-built-in'});
      await writer.close();
      var bank = await repository.importFile(file.path);
      final user = await UserDBHelper().database;
      await user.insert('YkbBankSyncState', {
        'bank_id': 'fixture',
        'manifest_fetched_at': DateTime.now().millisecondsSinceEpoch,
        'pending_json': jsonEncode([
          for (final id in ['c1', 'c2', 'c3'])
            {
              'id': id,
              'identityId': '38',
              'subjectId': 's',
              'title': id,
              'count': 1,
              'updatedAt': '2099-01-01T00:00:00Z',
            },
        ]),
      });
      Future<YkbBankSmartSyncResult> run() => http.runWithClient(
        () => YkbBankSmartSyncService.instance.run(
          bank: bank,
          maxChapters: 1,
          deferInstallIfMore: true,
        ),
        () => MockClient((req) async {
          final path = req.url.path;
          final data = path.endsWith('/subjectV2')
              ? [
                  {
                    'identity_id': '38',
                    'children': [
                      {'identity_id': '38'},
                    ],
                  },
                ]
              : path.endsWith('/chapter')
              ? (scenario == 'empty'
                    ? []
                    : [
                        {
                          'chapter_id': 's',
                          'title': 'subject',
                          'children': chapters,
                        },
                      ])
              : [
                  {
                    'id': req.bodyFields['primary_id'],
                    'title': 'new',
                    'cut_question': req.bodyFields['primary_id'] == 'c1'
                        ? '1'
                        : '0',
                  },
                ];
          return http.Response(jsonEncode({'code': 200, 'data': data}), 200);
        }),
      );
      try {
        final one = await run();
        expect(one.isSuccess, true);
        expect(one.installed, false);
        final pending = File(
          p.join(p.dirname(bank.localPath), 'fixture.delta-pending.sqlite'),
        );
        expect(await pending.exists(), true);
        expect(await user.query('YkbBankChapterState'), isEmpty);
        expect(
          await user.query('Question', where: 'id=?', whereArgs: ['c1']),
          isEmpty,
        );
        if (scenario == 'missing') {
          await pending.delete();
        } else if (scenario == 'corrupt') {
          await pending.writeAsString('corrupt fixture');
        } else if (scenario == 'legacy') {
          final staged = await openDatabase(pending.path);
          final row = (await staged.query('YkbDeltaChapter')).single;
          await user.insert(
            'YkbBankChapterState',
            Map<String, dynamic>.from(
              jsonDecode(row['state_json'] as String) as Map,
            ),
          );
          await staged.execute('DROP TABLE YkbDeltaMeta');
          await staged.execute('DROP TABLE YkbDeltaChapter');
          await staged.close();
          await File(
            '${pending.path}.basehash',
          ).writeAsString(bank.contentHash);
        } else if (scenario == 'empty') {
          await user.update(
            'YkbBankSyncState',
            {'pending_json': null},
            where: 'bank_id=?',
            whereArgs: ['fixture'],
          );
          final result = await run();
          expect(result.installed, true);
          final db = await QuestionBankDatabaseManager().openBank('fixture');
          expect(
            (await db.query(
              'Question',
              where: 'id=?',
              whereArgs: ['c1'],
            )).single['title'],
            'new',
          );
          expect((await user.query('YkbBankChapterState')).length, 1);
          return;
        } else if (scenario == 'sql_failure') {
          final staged = await openDatabase(pending.path);
          await staged.execute(
            "CREATE TRIGGER probe_failure BEFORE UPDATE ON Question WHEN NEW.id='c2' BEGIN SELECT RAISE(FAIL,'injected'); END",
          );
          await staged.close();
          expect((await run()).isSuccess, false);
          expect(await pending.exists(), true);
          final restored = await openDatabase(pending.path);
          expect(
            (await restored.query(
              'Question',
              where: 'id=?',
              whereArgs: ['c1'],
            )).single['title'],
            'new',
          );
          await restored.execute('DROP TRIGGER probe_failure');
          await restored.close();
          await user.update(
            'YkbBankSyncState',
            {'next_retry_at': 0},
            where: 'bank_id=?',
            whereArgs: ['fixture'],
          );
        } else {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool('sync_bank_smart_enabled', false);
          expect((await run()).isSuccess, false);
          expect(await pending.exists(), true);
          await prefs.setBool('sync_bank_smart_enabled', true);
        }
        await user.insert('Question', {
          'id': 'c1',
          'status': 1,
          'user_answer': 'A',
        });
        await user.execute(
          "CREATE TRIGGER forbid_full_refresh BEFORE DELETE ON QuestionRelations BEGIN SELECT RAISE(FAIL,'full refresh forbidden'); END",
        );
        if (['missing', 'corrupt', 'legacy'].contains(scenario)) {
          expect((await run()).isSuccess, true);
        }
        final two = await run();
        expect(two.isSuccess, true);
        final three = await run();
        expect(three.isSuccess, true);
        expect(three.installed, true);
        final db = await QuestionBankDatabaseManager().openBank('fixture');
        final rows = await db.query(
          'Question',
          columns: ['id', 'title'],
          orderBy: 'id',
        );

        expect(rows.firstWhere((r) => r['id'] == 'c1')['title'], 'new');
        final local = (await user.query(
          'Question',
          where: 'id=?',
          whereArgs: ['c1'],
        )).single;
        expect(local['user_answer'], 'A');
        expect(local['cut_question'], '1');
        expect(
          (await user.query(
            'IdentityChapter',
            where: 'chapter_id=?',
            whereArgs: ['c1'],
          )).single['correct'],
          1,
        );
        expect(rows.firstWhere((r) => r['id'] == 'c2')['title'], 'new');
        expect((await user.query('YkbBankChapterState')).length, 3);
      } finally {
        await DatabaseHelper().close();
        await QuestionBankDatabaseManager().closeAll();
        await UserDBHelper().close();
        await databaseFactory.setDatabasesPath(previous);
        await dir.delete(recursive: true);
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('目录中断后可续扫并在取消时立即中止而不卡死', () async {
    final dir = await Directory.systemTemp.createTemp('ykb46-manifest-');
    final previous = await getDatabasesPath();
    await databaseFactory.setDatabasesPath(p.join(dir.path, 'db'));
    SharedPreferences.setMockInitialValues({
      'loggedin': true,
      'token': 'fixture',
      'sync_bank_smart_enabled': true,
    });
    final repository = QuestionBankRepository();
    final chapters = [
      for (final id in ['c1', 'c2'])
        {
          'chapter_id': id,
          'title': id,
          'count': 1,
          'updated_at': '2099-01-01T00:00:00Z',
        },
    ];
    final file =
        await BankCreationService(
          request: (_, __) async => {
            'code': 200,
            'data': [
              {'chapter_id': 's', 'title': 'subject', 'children': chapters},
            ],
          },
          fetchChapter: (_, id) async => YkbChapterFetchResult(
            code: '200',
            message: '',
            questions: [
              {'id': id, 'title': 'old'},
            ],
          ),
        ).build(
          root: BankIdentityNode({
            'identity_id': '38',
            'title': 'medicine',
          }, []),
          bankId: 'fixture',
          name: 'medicine',
          version: '1.0.0',
          directory: dir,
        );
    final writer = await openDatabase(file.path);
    await writer.update('BankMeta', {'source': 'fixture-built-in'});
    await writer.close();
    final bank = await repository.importFile(file.path);
    final user = await UserDBHelper().database;

    var failSecondEntry = true;
    var cancelOnSecondEntry = false;
    final requestedEntries = <String>[];
    Future<YkbBankSmartSyncResult> run({bool manual = false}) =>
        http.runWithClient(
          () => YkbBankSmartSyncService.instance.run(bank: bank, manual: manual),
          () => MockClient((req) async {
            final path = req.url.path;
            if (path.endsWith('/subjectV2')) {
              return http.Response(
                jsonEncode({
                  'code': 200,
                  'data': [
                    {
                      'identity_id': '38',
                      'children': [
                        {'identity_id': '381'},
                        {'identity_id': '382'},
                      ],
                    },
                  ],
                }),
                200,
              );
            }
            if (path.endsWith('/chapter')) {
              final id = req.bodyFields['identity_id']!;
              requestedEntries.add(id);
              if (id == '382' && failSecondEntry) {
                return http.Response(
                  jsonEncode({'code': 500, 'msg': 'temp failure'}),
                  200,
                );
              }
              if (id == '382' && cancelOnSecondEntry) {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool(YkbBankSmartSyncService.keyEnabled, false);
                SyncCancellation.settingDisabled(
                  YkbBankSmartSyncService.keyEnabled,
                );
              }
              final chapter = id == '381' ? chapters[0] : chapters[1];
              return http.Response(
                jsonEncode({
                  'code': 200,
                  'data': [
                    {
                      'chapter_id': 's',
                      'title': 'subject',
                      'children': [chapter],
                    },
                  ],
                }),
                200,
              );
            }
            final qid = req.bodyFields['primary_id']!;
            return http.Response(
              jsonEncode({
                'code': 200,
                'data': [
                  {'id': qid, 'title': 'new'},
                ],
              }),
              200,
            );
          }),
        );

    try {
      // 1) 第一个身份拉取成功后第二个失败：保存游标和部分目录。
      final first = await run(manual: true);
      expect(first.isSuccess, isFalse);
      expect(requestedEntries, ['381', '382']);
      final midState = (await user.query(
        'YkbBankSyncState',
        where: 'bank_id=?',
        whereArgs: ['fixture'],
      )).single;
      expect(midState['manifest_cursor'], 1);
      expect(midState['manifest_partial_json'], isNotNull);

      // 2) 损坏的 partial JSON 会自动回退为从头扫描，并在取消时立即中止。
      await user.update(
        'YkbBankSyncState',
        {'manifest_partial_json': '{corrupt', 'next_retry_at': 0},
        where: 'bank_id=?',
        whereArgs: ['fixture'],
      );
      requestedEntries.clear();
      cancelOnSecondEntry = true;
      failSecondEntry = false;
      final cancelled = await run(manual: false);
      expect(cancelled.permanentStop, isTrue);
      expect(requestedEntries, ['381', '382']);

      // 3) 恢复开关并重造一次部分游标：续扫不再重请求 381，完成后清空游标并安装全部两章。
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(YkbBankSmartSyncService.keyEnabled, true);
      SyncCancellation.settingEnabled(YkbBankSmartSyncService.keyEnabled);
      cancelOnSecondEntry = false;
      failSecondEntry = true;
      requestedEntries.clear();
      await run(manual: true);
      expect(requestedEntries, ['381', '382']);

      failSecondEntry = false;
      requestedEntries.clear();
      final resumed = await run(manual: true);
      expect(resumed.isSuccess, isTrue, reason: resumed.error);
      expect(resumed.installed, isTrue);
      expect(requestedEntries, ['382']);
      final doneState = (await user.query(
        'YkbBankSyncState',
        where: 'bank_id=?',
        whereArgs: ['fixture'],
      )).single;
      expect(doneState['manifest_cursor'], 0);
      expect(doneState['manifest_partial_json'], isNull);
      expect(doneState['manifest_cursor_identity'], isNull);

      final db = await QuestionBankDatabaseManager().openBank('fixture');
      final rows = await db.query('Question', columns: ['id', 'title']);
      expect(rows.map((r) => r['title']).toSet(), {'new'});
    } finally {
      await DatabaseHelper().close();
      await QuestionBankDatabaseManager().closeAll();
      await UserDBHelper().close();
      await databaseFactory.setDatabasesPath(previous);
      await dir.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
