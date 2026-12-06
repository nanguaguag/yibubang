import 'package:crypto/crypto.dart';
import 'dart:convert';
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
  test('换库前、换库后未提交、提交后未清理三个崩溃窗口均可恢复', () async {
    final dir = await Directory.systemTemp.createTemp('bank-recovery-');
    final previous = await getDatabasesPath();
    await databaseFactory.setDatabasesPath(p.join(dir.path, 'db'));
    SharedPreferences.setMockInitialValues({});
    final repository = QuestionBankRepository();
    Future<File> artifact(String bankId, String version) async {
      final folder = await dir.createTemp('artifact-');
      return BankCreationService(
        request: (_, __) async => {
          'code': 200,
          'data': [
            {
              'chapter_id': 's',
              'children': [
                {'chapter_id': 'c', 'count': 1},
              ],
            },
          ],
        },
        fetchChapter: (_, __) async => YkbChapterFetchResult(
          code: '200',
          message: '',
          questions: [
            {'id': 'q', 'title': version},
          ],
        ),
      ).build(
        root: BankIdentityNode({'identity_id': '38'}, []),
        bankId: bankId,
        name: bankId,
        version: version,
        directory: folder,
      );
    }

    try {
      final expectedHashes = <String, String>{};
      final paths = <String, String>{};
      final user = await UserDBHelper().database;
      await user.insert('Question', {
        'id': 'q',
        'status': 2,
        'user_answer': 'B',
      });
      for (final phase in ['before_swap', 'after_swap', 'after_commit']) {
        final bank = await repository.importFile(
          (await artifact(phase, '1.0.0')).path,
        );
        paths[phase] = bank.localPath;
        final incoming = await artifact(phase, '2.0.0');
        final hash = sha256.convert(await incoming.readAsBytes()).toString();
        await File(bank.localPath).copy('${bank.localPath}.bak');
        if (phase != 'before_swap') await incoming.copy(bank.localPath);
        if (phase == 'after_commit') {
          await user.update(
            'QuestionBank',
            {'content_hash': hash, 'version': '2.0.0'},
            where: 'bank_id=?',
            whereArgs: [phase],
          );
        }
        expectedHashes[phase] = phase == 'after_commit'
            ? hash
            : bank.contentHash;
        await File('${bank.localPath}.install.json').writeAsString(
          jsonEncode({
            'hash': hash,
            'base_hash': bank.contentHash,
            'had_original': true,
          }),
        );
      }
      // 首屏按需初始化自建库与后台目录扫描并发，恢复必须共用同一 Future。
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('activeBankId', 'after_swap');
      await Future.wait([
        repository.initializeActiveBank(),
        repository.initialize(),
      ]);
      for (final phase in paths.keys) {
        final db = await QuestionBankDatabaseManager().openBank(phase);
        expect(
          (await db.query('Question')).single['title'],
          phase == 'after_commit' ? '2.0.0' : '1.0.0',
        );
        expect(
          (await repository.find(phase))!.contentHash,
          expectedHashes[phase],
        );
        expect(await File('${paths[phase]}.install.json').exists(), false);
        expect(await File('${paths[phase]}.bak').exists(), true);
      }
      expect((await user.query('Question')).single['user_answer'], 'B');
    } finally {
      await DatabaseHelper().close();
      await QuestionBankDatabaseManager().closeAll();
      await UserDBHelper().close();
      await databaseFactory.setDatabasesPath(previous);
      await dir.delete(recursive: true);
    }
  });
}
