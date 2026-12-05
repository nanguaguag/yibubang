import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yibubang/services/ykb_pull_service.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:yibubang/db/database_helper.dart';
import 'package:yibubang/db/question_bank_manager.dart';
import 'package:yibubang/repositories/question_bank_repository.dart';
import 'package:yibubang/services/bank_creation_service.dart';
import 'package:yibubang/services/ykb_bank_sync_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  test('拉取按百条提交，后续事务失败保留首批，重放不重复流水', () async {
    final dir = await Directory.systemTemp.createTemp('ykb-pull-batch-');
    final previous = await getDatabasesPath();
    await databaseFactory.setDatabasesPath(p.join(dir.path, 'db'));
    SharedPreferences.setMockInitialValues({'loggedin': true, 'user_id': 'u'});
    try {
      final artifact =
          await BankCreationService(
            request: (_, __) async => {
              'code': 200,
              'data': [
                {
                  'chapter_id': 's',
                  'children': [
                    {'chapter_id': 'c', 'count': 250},
                  ],
                },
              ],
            },
            fetchChapter: (_, __) async => YkbChapterFetchResult(
              code: '200',
              message: '',
              questions: [
                for (var i = 0; i < 250; i++) {'id': 'q$i', 'title': 'q$i'},
              ],
            ),
          ).build(
            root: BankIdentityNode({'identity_id': '38'}, []),
            bankId: 'fixture',
            name: 'fixture',
            version: '1.0.0',
            directory: dir,
          );
      final bank = await QuestionBankRepository().importFile(artifact.path);
      final user = await UserDBHelper().database;
      await user.execute(
        "CREATE TRIGGER fail_second_batch BEFORE INSERT ON Question WHEN NEW.id='q150' BEGIN SELECT RAISE(FAIL,'injected'); END",
      );
      await http.runWithClient(
        () async {
          final first = await YkbPullService.pullForBank(bank);
          expect(first.isSuccess, false);
          expect((await user.query('Question')).length, 100);
          expect((await user.query('Activities')).length, 100);
          expect((await user.query('IdentityChapter')).single['correct'], 100);
          await user.execute('DROP TRIGGER fail_second_batch');
          final recovered = await YkbPullService.pullForBank(bank);
          expect(recovered.isSuccess, true);
          expect((await user.query('Question')).length, 250);
          expect((await user.query('Activities')).length, 250);
          expect((await user.query('IdentityChapter')).single['correct'], 250);
        },
        () => MockClient((request) async {
          expect(request.url.path.endsWith('/userAnswer'), true);
          return http.Response(
            jsonEncode({
              'code': 200,
              'data': [
                for (var i = 0; i < 250; i++)
                  {
                    'id': 'a$i',
                    'question_id': 'q$i',
                    'answer': 'A',
                    'is_right': '1',
                    'ctime': '1700000000',
                  },
              ],
            }),
            200,
          );
        }),
      );
    } finally {
      await DatabaseHelper().close();
      await QuestionBankDatabaseManager().closeAll();
      await UserDBHelper().close();
      await databaseFactory.setDatabasesPath(previous);
      await dir.delete(recursive: true);
    }
  });
}
