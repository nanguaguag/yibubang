// 复用正式回归场景，便于单独运行审计探针。
import 'dart:async';
import 'dart:convert';
import 'package:yibubang/models/question_bank.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:yibubang/db/cloud_outbox.dart';
import 'package:yibubang/db/database_helper.dart';
import 'package:yibubang/db/durable_sync_queue.dart';
import 'package:yibubang/db/question_bank_manager.dart';
import 'package:yibubang/models/question.dart';
import 'package:yibubang/models/question_label.dart';
import 'package:yibubang/screens/search_page.dart';
import 'package:yibubang/repositories/question_search_repository.dart';
import 'package:yibubang/repositories/question_bank_repository.dart';
import 'package:yibubang/screens/question_detail/question_stat_view.dart';
import 'package:yibubang/services/bank_creation_service.dart';
import 'package:yibubang/services/ykb_bank_smart_sync_service.dart';
import 'package:yibubang/services/ykb_bank_sync_service.dart';
import 'package:yibubang/services/ykb_sync_service.dart';

class _DelayedSearch extends QuestionSearchRepository {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<QuestionBank>> listSearchBanks() async => [
    QuestionBank.fromMap({'bank_id': 'bank'}),
  ];

  @override
  Future<Map<String, List<QuestionSearchResult>>> loadPage(
    String keyword,
    Map<String, String?> afterIds, {
    bool Function()? isCurrent,
  }) async {
    if (keyword == 'earlier') {
      started.complete();
      await release.future;
      expect(isCurrent!(), isFalse);
    }
    return {
      'bank': [
        QuestionSearchResult(
          questionId: keyword,
          bankId: 'bank',
          bankName: keyword,
          title: keyword,
        ),
      ],
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  testWidgets('同题重建复用统计，换号和换题重新请求', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var count = 0;
    final q = Question(id: '1', userAnswer: '');
    final uq = UserQuestion(
      id: '1',
      chapterId: 'c',
      chapterParentId: 's',
      userAnswer: 'A',
      status: 1,
      collection: 0,
    );
    await http.runWithClient(
      () async {
        for (var i = 0; i < 5; i++) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: QuestionStatView(question: q, userQuestion: uq),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }
        expect(count, 1);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('user_id', 'new-owner');
        await prefs.setBool('loggedin', true);
        for (final question in [q, Question(id: '2', userAnswer: '')]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: QuestionStatView(question: question, userQuestion: uq),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }
      },
      () => MockClient((req) async {
        expect(req.url.path, endsWith('/allquestion/main/stat'));
        count++;
        return http.Response('{"code":200,"data":null}', 200);
      }),
    );
    debugPrint('stat requests=$count');
    expect(count, 3);
  });

  group('隔离用户库', () {
    late Directory dir;
    late String previous;
    late Database db;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('ybb36-');
      previous = await getDatabasesPath();
      await databaseFactory.setDatabasesPath(p.join(dir.path, 'db'));
      SharedPreferences.setMockInitialValues({
        'loggedin': true,
        'token': 'fixture',
        'user_id': 'test-owner',
      });
      db = await UserDBHelper().database;
    });
    tearDown(() async {
      DurableSyncQueue.cancelWakeups();
      await DatabaseHelper().close();
      await QuestionBankDatabaseManager().closeAll();
      await UserDBHelper().close();
      await databaseFactory.setDatabasesPath(previous);
      await dir.delete(recursive: true);
    });

    testWidgets('没有可检索题库时搜索收起进度条', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: QuestionSearchPage()));
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      await tester.runAsync(() async {
        expect(await QuestionSearchRepository().listSearchBanks(), isEmpty);
        // 直接等待 TextField 的实际异步提交回调，避免通过固定延迟推断请求已结束。
        final submit = field.onSubmitted as Future<void> Function(String);
        await submit('probe');
      });
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('暂无可搜索的题库'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('先发的搜索最后返回也不能覆盖新结果', (tester) async {
      final repo = _DelayedSearch();
      await tester.pumpWidget(
        MaterialApp(home: QuestionSearchPage(repository: repo)),
      );
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      final submit = field.onSubmitted as Future<void> Function(String);
      final old = submit('earlier');
      await repo.started.future;
      await submit('later');
      repo.release.complete();
      await old;
      await tester.pump();
      expect(find.textContaining('earlier', findRichText: true), findsNothing);
      expect(find.textContaining('later', findRichText: true), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('按末题 ID 翻页时无重复遗漏，过期请求停止查库', () async {
      final file =
          await BankCreationService(
            request: (_, __) async => {
              'code': 200,
              'data': [
                {
                  'chapter_id': 's',
                  'children': [
                    {'chapter_id': 'c', 'count': 162},
                  ],
                },
              ],
            },
            fetchChapter: (_, __) async => YkbChapterFetchResult(
              code: '200',
              message: '',
              questions: [
                for (var i = 0; i < 162; i++)
                  {'id': 'q$i', 'title': i == 100 ? '其他' : '中文题目'},
              ],
            ),
          ).build(
            root: BankIdentityNode({'identity_id': '38'}, []),
            bankId: 'search',
            name: '检索',
            version: '1.0.0',
            directory: dir,
          );
      await QuestionBankDatabaseManager().openBank(
        'search',
        filePath: file.path,
      );
      final repo = QuestionSearchRepository();
      final seen = <String>[];
      for (final count in [80, 80, 1]) {
        final page = await repo.loadPage('中文', {'search': seen.lastOrNull});
        expect(page['search'], hasLength(count));
        seen.addAll(page['search']!.map((v) => v.questionId));
      }
      expect(
        seen,
        [
          for (var i = 0; i < 162; i++)
            if (i != 100) 'q$i',
        ]..sort(),
      );
      expect(
        await repo.loadPage('中文', {'search': null}, isCurrent: () => false),
        isEmpty,
      );
    });

    test('不完整或非整数确认不能清理待发序号', () async {
      await CloudOutbox.bind(db, 'test');
      await db.insert('Question', {'id': 'q', 'status': 1});
      final seq = (await db.query('CloudOutbox')).single['seq'] as int;
      await expectLater(
        CloudOutbox.acknowledge(db, 'test', [seq], [seq + 0.5]),
        throwsFormatException,
      );
      expect(await db.query('CloudOutbox'), hasLength(1));
    });

    test('标签兼容数字和字符串成功码', () async {
      for (final code in [200, '200']) {
        final result = await http.runWithClient(
          () => fetchQuestionLabels(
            Question(id: 'labels-${code.runtimeType}', userAnswer: ''),
          ),
          () => MockClient(
            (_) async => http.Response(
              jsonEncode({
                'code': code,
                'data': [
                  {'id': '1', 'label': 'test'},
                ],
              }),
              200,
            ),
          ),
        );
        expect(result, hasLength(1));
      }
    });

    test('拉取旧闪卡保留在途修改，后续组包读出新值', () async {
      await CloudOutbox.bind(db, 'test');
      final old = {
        'id': 'fc',
        'front': 'old',
        'back': 'back',
        'created_at': 1,
        'updated_at': 1,
      };
      await db.insert('CustomFlashcards', old);
      final seq = (await db.query('CloudOutbox')).single['seq'] as int;
      await db.update(
        'CustomFlashcards',
        {'front': 'new', 'updated_at': 2},
        where: 'id=?',
        whereArgs: ['fc'],
      );
      await CloudOutbox.acknowledge(db, 'test', [seq], [seq]);
      await CloudOutbox.mergePageBatched(db, 'test', {
        'pull_activities': [],
        'pull_questions': [],
        'pull_flashcards': [old],
        'next_cursor': 1,
        'high_watermark': 1,
        'has_more': false,
      }, 0);
      final pending = (await db.query('CloudOutbox')).single;
      final mutation = await CloudOutbox.mutation(db, pending);
      debugPrint(
        'pending seq=${pending["seq"]} next front=${(mutation["payload"] as Map)["front"]}',
      );
      expect(pending['seq'], greaterThan(seq));
      expect((mutation['payload'] as Map)['front'], 'new');
    });

    for (final sample in [
      (
        table: 'SpacedReviewItem',
        key: 'item_id',
        field: 'pull_spaced_items',
        old: <String, Object?>{
          'item_id': 'q',
          'item_type': 'question',
          'state': 2,
          'last_review_at': 1,
          'reps': 1,
        },
        edit: <String, Object?>{'reps': 2, 'last_review_at': 2},
      ),
      (
        table: 'ReviewPlans',
        key: 'id',
        field: 'pull_review_plans',
        old: <String, Object?>{
          'id': 'p',
          'name': 'old',
          'created_at': 1,
          'updated_at': 1,
        },
        edit: <String, Object?>{'name': 'new', 'updated_at': 2},
      ),
    ]) {
      test('${sample.table} 的新编辑在拉取旧结果后保留', () async {
        await CloudOutbox.bind(db, 'test');
        await db.insert(sample.table, sample.old);
        final seq = (await db.query('CloudOutbox')).single['seq'] as int;
        await db.update(
          sample.table,
          sample.edit,
          where: '${sample.key}=?',
          whereArgs: [sample.old[sample.key]],
        );
        await CloudOutbox.acknowledge(db, 'test', [seq], [seq]);
        await CloudOutbox.mergePageBatched(db, 'test', {
          'pull_activities': [],
          'pull_questions': [],
          sample.field: [sample.old],
          'next_cursor': 1,
          'high_watermark': 1,
          'has_more': false,
        }, 0);
        final pending = (await db.query('CloudOutbox')).single;
        expect(pending['seq'], greaterThan(seq));
        final mutation = await CloudOutbox.mutation(db, pending);
        for (final field in sample.edit.keys) {
          expect((mutation['payload'] as Map)[field], sample.edit[field]);
        }
      });
    }

    test('队列预取后被重做删除的旧答题不发包', () async {
      for (final id in ['a', 'b']) {
        await DurableSyncQueue.enqueue(
          'YkbSyncQueue',
          YkbSyncQueueItem(
            id: id,
            type: 'answer',
            itemId: id,
            payload: {'q': id},
            createdAt: 1,
          ).toMap(),
        );
      }
      final sent = <String>[];
      await DurableSyncQueue.run('YkbSyncQueue', (row) async {
        final id = row['id'] as String;
        sent.add(id);
        if (id == 'a') {
          final n = await db.delete(
            'YkbSyncQueue',
            where: "item_id=? AND queue_state='pending'",
            whereArgs: ['b'],
          );
          expect(n, 1);
        }
        return true;
      });
      debugPrint('executed=$sent');
      expect(sent, ['a']);
    });

    test('模拟收到请求后连接被重置，答题暂停等待核对', () async {
      await DurableSyncQueue.enqueue(
        'YkbSyncQueue',
        YkbSyncQueueItem(
          id: 'a',
          type: 'answer',
          itemId: 'a',
          payload: {'answer': 'A'},
          createdAt: 1,
        ).toMap(),
      );
      var received = 0;
      await http.runWithClient(
        () => YkbSyncService.instance.processQueue(),
        () => MockClient((req) async {
          received++;
          throw const SocketException('Connection reset by peer');
        }),
      );
      final item = (await db.query('YkbSyncQueue')).single;
      debugPrint(
        'received=$received state=${item["queue_state"]} retry=${item["retry_count"]}',
      );
      expect(received, 1);
      expect(item['queue_state'], 'paused');
      expect(item['retry_count'], 1);
    });

    test('待发送任务被修改或暂停后，不执行预取的旧版本', () async {
      for (final id in ['a', 'b', 'c']) {
        await DurableSyncQueue.enqueue(
          'YkbSyncQueue',
          YkbSyncQueueItem(
            id: id,
            type: 'answer',
            itemId: id,
            payload: {'q': id},
            createdAt: 1,
          ).toMap(),
        );
      }
      final sent = <String>[];
      await DurableSyncQueue.run('YkbSyncQueue', (row) async {
        sent.add(row['payload'] as String);
        if (row['id'] == 'a') {
          await db.update(
            'YkbSyncQueue',
            {
              'payload': jsonEncode({'q': 'new'}),
            },
            where: 'id=?',
            whereArgs: ['b'],
          );
          await db.update(
            'YkbSyncQueue',
            {'queue_state': 'paused'},
            where: 'id=?',
            whereArgs: ['c'],
          );
        }
        return true;
      });
      expect(sent.map((s) => jsonDecode(s)['q']), ['a', 'new']);
      expect((await db.query('YkbSyncQueue')).single['queue_state'], 'paused');
    });

    test('暂存与无权限混合时的续传和安装产物', () async {
      final ids = List.generate(14, (i) => 'c${i + 1}');
      final file =
          await BankCreationService(
            request: (_, __) async => {
              'code': 200,
              'data': [
                {
                  'chapter_id': 's',
                  'title': 'subject',
                  'children': [
                    for (final id in ids)
                      {'chapter_id': id, 'title': id, 'count': 1},
                  ],
                },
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
      // 仅变更导入前的合成夹具，正式文件只读。
      final tmp = await openDatabase(file.path);
      await tmp.update('BankMeta', {'source': 'fixture-built-in'});
      await tmp.close();
      final bank = await QuestionBankRepository().importFile(file.path);
      await db.insert('YkbBankSyncState', {
        'bank_id': 'fixture',
        'manifest_fetched_at': DateTime.now().millisecondsSinceEpoch,
        'pending_json': jsonEncode([
          for (final id in ids)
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
      final calls = <String>[];
      Future<YkbBankSmartSyncResult> run({int? max}) => http.runWithClient(
        () => YkbBankSmartSyncService.instance.run(
          bank: bank,
          maxChapters: max,
          deferInstallIfMore: true,
        ),
        () => MockClient((req) async {
          final id = req.bodyFields['primary_id']!;
          calls.add(id);
          if (id != 'c1' && id != 'c14') {
            return http.Response('{"code":203}', 200);
          }
          return http.Response(
            jsonEncode({
              'code': 200,
              'data': [
                {
                  'id': id,
                  'title': 'new',
                  'cut_question': id == 'c1' ? '1' : '0',
                },
              ],
            }),
            200,
          );
        }),
      );
      final first = await run();
      expect(first.isSuccess, true);
      expect(first.installed, false);
      expect(first.remainingChapters, 2);
      expect(calls, ids.take(12).toList());
      calls.clear();
      final second = await run();
      expect(second.error, isNull);
      expect(second.installed, true);
      expect(second.remainingChapters, 0);
      expect(calls, ['c13', 'c14']);
      final published = await QuestionBankDatabaseManager().openBank('fixture');
      expect(
        await published.rawQuery(
          "SELECT name FROM sqlite_master WHERE name IN ('YkbDeltaMeta','YkbDeltaChapter')",
        ),
        isEmpty,
      );
      expect(
        latin1.decode(await File(published.path).readAsBytes()),
        isNot(contains('test-owner')),
      );
      expect(
        (await db.query(
          'Question',
          where: 'id=?',
          whereArgs: ['c1'],
        )).single['cut_question'].toString(),
        '1',
      );
    }, timeout: const Timeout(Duration(minutes: 4)));
  });
}
