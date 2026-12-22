import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/question_bank.dart';

/// 暂存内容与章节日志在同一个 SQLite 事务中提交。用户库只记录正式安装状态。
class BankSyncStaging {
  final String path;
  final String baseHash;
  final String scope;
  final states = <String, Map<String, dynamic>>{};
  final cuts = <Map<String, dynamic>>[];
  bool legacy = false;

  BankSyncStaging(QuestionBank bank, this.scope)
    : path = p.join(
        p.dirname(bank.localPath),
        '${bank.bankId}.delta-pending.sqlite',
      ),
      baseHash = bank.contentHash;

  Set<String> get affectedChapters => states.values
      .map((row) => row['local_chapter_id']?.toString() ?? '')
      .where((id) => id.isNotEmpty)
      .toSet();

  Future<void> recover() async {
    states.clear();
    cuts.clear();
    final file = File(path);
    legacy = await File('$path.basehash').exists();
    if (!await file.exists()) return;
    Database? db;
    var valid = false;
    try {
      // 私有暂存库允许 SQLite 先恢复进程强杀留下的热回滚日志。
      // 只读连接无法完成恢复（SQLITE_READONLY_ROLLBACK），会把有效断点误判为损坏。
      // 此路径不是正式题库；正式题库仍由题库管理器以只读方式打开。
      db = await openDatabase(path, singleInstance: false);
      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE name='YkbDeltaMeta'",
      );
      if (tables.isEmpty) {
        legacy = true;
      } else {
        final meta = await db.query('YkbDeltaMeta');
        valid =
            meta.length == 1 &&
            meta.single['base_hash'] == baseHash &&
            meta.single['scope'] == scope;
        if (valid) {
          for (final row in await db.query('YkbDeltaChapter')) {
            final state = Map<String, dynamic>.from(
              jsonDecode(row['state_json'] as String) as Map,
            );
            states[state['remote_chapter_id'] as String] = state;
            cuts.addAll(
              (jsonDecode(row['cuts_json'] as String) as List).map(
                (cut) => Map<String, dynamic>.from(cut as Map),
              ),
            );
          }
        }
      }
    } catch (_) {
      // 完整网络队列保留在用户库，损坏的暂存内容可以从正式基线安全重放。
      valid = false;
    } finally {
      await db?.close();
    }
    if (!valid) await discard();
  }

  Future<void> createIfNeeded(String livePath) async {
    if (await File(path).exists()) return;
    final copying = File('$path.copying');
    await File(livePath).copy(copying.path);
    final db = await openDatabase(copying.path, singleInstance: false);
    try {
      await _secureDelete(db);
      await db.transaction((tx) async {
        await tx.execute(
          'CREATE INDEX IF NOT EXISTS idx_delta_chapter ON IdentityQuestion(chapter_id,subject_id,identity_id,question_id)',
        );
        await tx.execute(
          'CREATE TABLE IF NOT EXISTS YkbDeltaMeta(base_hash TEXT, scope TEXT)',
        );
        await tx.execute(
          'CREATE TABLE IF NOT EXISTS YkbDeltaChapter(remote_id TEXT PRIMARY KEY, state_json TEXT NOT NULL, cuts_json TEXT NOT NULL)',
        );
        await tx.delete('YkbDeltaMeta');
        await tx.delete('YkbDeltaChapter');
        await tx.insert('YkbDeltaMeta', {
          'base_hash': baseHash,
          'scope': scope,
        });
      });
    } finally {
      await db.close();
    }
    await copying.rename(path);
  }

  Future<void> prepareVersion(String version, int nowMs) async {
    final db = await openDatabase(path, singleInstance: false);
    try {
      await db.rawUpdate(
        'UPDATE BankMeta SET version=?, generated_at=?, '
        'question_count=(SELECT COUNT(*) FROM Question), '
        'relation_count=(SELECT COUNT(*) FROM IdentityQuestion), '
        'chapter_count=(SELECT COUNT(*) FROM Chapter), '
        'subject_count=(SELECT COUNT(*) FROM Subject)',
        [version, nowMs ~/ 1000],
      );
    } finally {
      await db.close();
    }
  }

  static Future<void> _secureDelete(Database db) async {
    final result = await db.rawQuery('PRAGMA secure_delete=ON');
    if (result.single.values.first.toString() != '1') {
      throw StateError('无法安全清理同步日志');
    }
  }

  /// 只清理待发布的临时副本，原暂存库保留完整的崩溃恢复日志。
  static Future<void> cleanInstallCopy(String stagingPath) async {
    if (!stagingPath.endsWith('.sqlite.staging')) {
      throw ArgumentError.value(stagingPath, 'stagingPath');
    }
    final db = await openDatabase(stagingPath, singleInstance: false);
    try {
      // 清零被释放的日志页，避免在发布文件中留下账号和斩题 ID。
      await _secureDelete(db);
      await db.transaction((tx) async {
        await tx.execute('DROP TABLE YkbDeltaChapter');
        await tx.execute('DROP TABLE YkbDeltaMeta');
      });
    } finally {
      await db.close();
    }
  }

  static Future<void> record(
    DatabaseExecutor tx,
    Map<String, dynamic> state,
    List<Map<String, dynamic>> cuts,
  ) async {
    await tx.insert('YkbDeltaChapter', {
      'remote_id': state['remote_chapter_id'],
      'state_json': jsonEncode(state),
      'cuts_json': jsonEncode(cuts),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> discard() async {
    states.clear();
    cuts.clear();
    for (final suffix in [
      '',
      '-journal',
      '-wal',
      '-shm',
      '.basehash',
      '.copying',
    ]) {
      final file = File('$path$suffix');
      if (await file.exists()) await file.delete();
    }
  }
}
