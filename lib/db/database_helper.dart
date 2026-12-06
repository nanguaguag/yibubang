import 'user_database_replacement.dart';
import 'ai_search_store.dart';
import 'review_events.dart';
import 'question_projection.dart';
export 'user_database_coordinator.dart' show UserDatabaseVersion;
import 'user_database_coordinator.dart';
import 'cloud_outbox.dart';
import 'durable_sync_queue.dart';
import 'note_sync_store.dart';
import 'package:sqflite/sqflite.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'dart:io';
import 'dart:async';
import 'dart:math';
import 'package:shared_preferences/shared_preferences.dart';
import 'question_bank_manager.dart';

final Random _secureRandom = Random.secure();
int _simpleIdSequence = 0;

/// 生成高并发防碰撞唯一主键 ID。
///
/// 结合微秒级时间戳、进程内自增序数与安全随机数：
/// 1. `DateTime.now().microsecondsSinceEpoch`: 微秒级时间基准；
/// 2. `_simpleIdSequence`: 循环递增计数器 (0~999)，彻底解决单 CPU 紧密循环 (如批量修复或导入) 同微秒内碰撞；
/// 3. `_secureRandom`: 6 位安全随机数 (100000~999999)，防止多实例或跨设备同时间戳碰撞。
String generateSimpleId() {
  final timestamp = DateTime.now().microsecondsSinceEpoch;
  _simpleIdSequence = (_simpleIdSequence + 1) % 1000;
  final seq = _simpleIdSequence.toString().padLeft(3, '0');
  final random = _secureRandom.nextInt(900000) + 100000;
  return '$timestamp$seq$random';
}

Future<void> dropAllTriggers(Database db) async {
  final triggers = await db.rawQuery('''
      SELECT name
      FROM sqlite_master
      WHERE type = 'trigger';
    ''');

  for (final row in triggers) {
    final triggerName = row['name'] as String;
    await db.execute('DROP TRIGGER IF EXISTS $triggerName');
    debugPrint(triggerName);
  }
}

class DatabaseHelper {
  static final DatabaseHelper _instance = DatabaseHelper._internal();
  factory DatabaseHelper() => _instance;
  static Database? _database;

  @visibleForTesting
  static void setDatabaseForTesting(Database? db) {
    _database = db;
  }

  DatabaseHelper._internal();

  // Open the database
  Future<Database> get database async {
    if (_database != null) return _database!;

    // Initialize database if it's not already done
    _database = await _initDB();
    // 由于数据完整性检查会严重影响性能，暂时禁用
    // dropAllTriggers(_database!); // 删除所有触发器
    // await checkDatabaseIntegrity(); // 添加完整性检查
    return _database!;
  }

  // Initialize the database
  Future<Database> _initDB() async {
    final prefs = await SharedPreferences.getInstance();
    final bankId = prefs.getString('activeBankId') ?? 'dental_final';
    final bankManager = QuestionBankDatabaseManager();
    final bankPath = await bankManager.pathFor(bankId);
    if (await File(bankPath).exists()) {
      try {
        return await bankManager.openBank(bankId);
      } catch (error) {
        debugPrint('当前题库校验失败，将尝试旧题库回退：$error');
      }
    }

    // 老版本题库保留为只读回退库，但必须尊重题库管理中的启用状态。
    // 用户明确禁用后不再静默回退，避免页面显示的新题库与实际连接不一致。
    final legacyPath = join(await getDatabasesPath(), 'question_data.sqlite');
    if (await File(legacyPath).exists() && await _legacyFallbackEnabled()) {
      await prefs.setString('activeBankId', 'legacy_combined');
      return openDatabase(legacyPath, readOnly: true, singleInstance: false);
    }
    throw Exception("题库文件不存在或已禁用。请在题库管理中启用、导入或下载题库！");
  }

  Future<bool> _legacyFallbackEnabled() async {
    try {
      final rows = await (await UserDBHelper().database).query(
        'QuestionBank',
        columns: ['enabled'],
        where: 'bank_id = ?',
        whereArgs: ['legacy_combined'],
        limit: 1,
      );
      // 目录初始化失败时没有记录，仍允许老用户安全回退；一旦用户在
      // 管理页面明确关闭，记录值为 0，必须禁止回退。
      return rows.isEmpty || (rows.first['enabled'] as num?) == 1;
    } catch (error) {
      debugPrint('读取旧版题库启用状态失败，保留兼容回退：$error');
      return true;
    }
  }

  Future<void> close() async {
    final database = _database;
    _database = null;
    if (database != null && database.isOpen) await database.close();
  }

  Future<void> switchBank(String bankId) async {
    final oldDatabase = _database;
    _database = null;
    if (oldDatabase != null && oldDatabase.isOpen) {
      await oldDatabase.close();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('activeBankId', bankId);
  }

  /// 检查数据库完整性
  Future<void> checkDatabaseIntegrity([Database? db]) async {
    final database = db ?? _database;
    if (database == null) {
      debugPrint('Question data 数据库尚未初始化，跳过完整性检查');
      return;
    }

    try {
      final result = await database.rawQuery('PRAGMA integrity_check;');
      final checkResult = result.first.values.first;
      if (checkResult != 'ok') {
        debugPrint('❌ Question data 数据库完整性检查失败: $checkResult');
        // 你可以选择在这里抛出异常或自动备份、恢复等
      } else {
        debugPrint('✅ Question data 数据库完整性良好');
      }
    } catch (e) {
      debugPrint('⚠️ Question data 执行完整性检查出错: $e');
    }
  }

  // Insert data into table
  Future<int> insert(String table, Map<String, dynamic> data) async {
    final db = await database;
    return await db.insert(table, data);
  }

  // Get all records from a table
  Future<List<Map<String, dynamic>>> getAll(String table) async {
    final db = await database;
    return await db.query(table);
  }

  // Get records by condition
  Future<List<Map<String, dynamic>>> getByCondition(
    String table,
    String condition,
    List<dynamic> args,
  ) async {
    final db = await database;
    return await db.query(table, where: condition, whereArgs: args);
  }

  Future<List<Map<String, dynamic>>> getByRawQuery(
    String sql,
    List<dynamic> arguments,
  ) async {
    final db = await database; // 你已经初始化好的数据库
    return await db.rawQuery(sql, arguments);
  }

  Future<int> getCountByCondition(
    String table,
    String condition,
    List<dynamic> args,
  ) async {
    final db = await database;
    // 使用rawQuery来查询符合条件的记录数
    final count = await db.rawQuery(
      'SELECT COUNT(*) FROM $table WHERE $condition',
      args,
    );
    // 返回查询结果中的第一个值
    return Sqflite.firstIntValue(count) ?? 0;
  }

  // Update a record
  Future<int> update(
    String table,
    Map<String, dynamic> data,
    String condition,
    List<dynamic> args,
  ) async {
    final db = await database;
    return await db.update(table, data, where: condition, whereArgs: args);
  }

  // Delete a record
  Future<int> delete(String table, String condition, List<dynamic> args) async {
    final db = await database;
    return await db.delete(table, where: condition, whereArgs: args);
  }

  Future<String> getDatabasePath() async {
    final prefs = await SharedPreferences.getInstance();
    final bankId = prefs.getString('activeBankId') ?? 'dental_final';
    final bankPath = await QuestionBankDatabaseManager().pathFor(bankId);
    if (await File(bankPath).exists()) {
      final validation = await QuestionBankDatabaseManager().validateFile(
        bankPath,
        expectedBankId: bankId,
      );
      if (validation.isValid) return bankPath;
    }
    final legacyPath = join(await getDatabasesPath(), 'question_data.sqlite');
    if (await File(legacyPath).exists() && await _legacyFallbackEnabled()) {
      return legacyPath;
    }
    return bankPath;
  }

  /// 根据科目ID与章节ID解析科目名称（课程名）与章节名称
  static Future<Map<String, String>> resolveSubjectAndChapter({
    String? subjectId,
    String? chapterId,
    String? knownChapterName,
  }) async {
    String subjectName = '';
    String chapterName = knownChapterName ?? '';
    final hasSubject = subjectId != null && subjectId.isNotEmpty;
    final hasChapter = chapterId != null && chapterId.isNotEmpty;
    if (!hasSubject && (!hasChapter || chapterName.isNotEmpty)) {
      return {'subject': subjectName, 'chapter': chapterName};
    }
    try {
      final db = await DatabaseHelper().database;
      if (hasSubject) {
        final rows = await db.rawQuery(
          'SELECT name FROM Subject WHERE id = ? LIMIT 1',
          [subjectId],
        );
        if (rows.isNotEmpty) {
          subjectName = rows.first['name'] as String? ?? '';
        }
      }
      if (chapterName.isEmpty && hasChapter) {
        final rows = await db.rawQuery(
          'SELECT name FROM Chapter WHERE id = ? LIMIT 1',
          [chapterId],
        );
        if (rows.isNotEmpty) {
          chapterName = rows.first['name'] as String? ?? '';
        }
      }
    } catch (e) {
      debugPrint('[DatabaseHelper] 解析科目与章节名称失败: $e');
    }
    return {'subject': subjectName, 'chapter': chapterName};
  }
}

class UserDBHelper {
  static final UserDBHelper _instance = UserDBHelper._internal();
  factory UserDBHelper() => _instance;
  UserDBHelper._internal();

  static const schemaVersion = 26;
  static Database? _database;

  Future<Database> get database =>
      UserDatabaseCoordinator.instance.run(() async {
        if (_database != null && _database!.isOpen) return _database!;
        // 开库也进入临界区，避免并发初始化或维护期间重新打开。
        _database = CoordinatedUserDatabase(await _initDatabase());
        return _database!;
      });

  Future<Database> _initDatabase() async {
    String path = join(await getDatabasesPath(), 'user_data.sqlite');
    await recoverUserDatabaseReplacement(path);
    return _openUserDatabase(path);
  }

  Future<Database> _openUserDatabase(String path) async {
    return await openDatabase(
      path,
      version: schemaVersion,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA busy_timeout = 10000');
        // 用户库为高频写库：WAL 提升并发写性能，同时保证导出前关闭连接即可完整落盘。
        // 注意：Android 原生 SQLiteDatabase.execSQL 禁止执行有返回值的 PRAGMA（如 journal_mode），
        // 否则会抛出 "Queries can be performed using SQLiteDatabase query or rawQuery methods only."
        // 必须统一使用 rawQuery 执行。
        try {
          await db.rawQuery('PRAGMA journal_mode = WAL');
        } catch (e) {
          debugPrint('[UserDBHelper] 配置 WAL 失败: $e');
        }
        try {
          // 显式开启外键约束（Android 上 SQLite 默认关闭）：
          // 否则 Notes.question_id -> Question.id 的 FOREIGN KEY 形同虚设。
          // 写入侧已配合在 saveNote 中先补 Question 兜底行。
          await db.rawQuery('PRAGMA foreign_keys = ON');
        } catch (e) {
          debugPrint('[UserDBHelper] 配置 foreign_keys 失败: $e');
        }
      },
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
      onOpen: (db) async {
        try {
          final verRes = await db.rawQuery(
            'SELECT sqlite_version() AS version',
          );
          if (verRes.isNotEmpty) {
            debugPrint(
              '[UserDBHelper] SQLite 引擎版本: ${verRes.first["version"]}',
            );
          }
        } catch (e) {
          debugPrint('[UserDBHelper] 获取 SQLite 版本失败: $e');
        }
        try {
          await _upgradeReviewPlansV15(db);
        } catch (e) {
          debugPrint('[UserDBHelper] onOpen 检查 ReviewPlans 失败: $e');
        }
        try {
          await _repairCustomFlashcards(db);
        } catch (e) {
          debugPrint('[UserDBHelper] onOpen 自愈 CustomFlashcards 失败: $e');
        }
        try {
          await _repairNotesForeignKey(db);
        } catch (e) {
          debugPrint('[UserDBHelper] onOpen 自愈 Notes 表外键失败: $e');
          rethrow; // 原表仍保留，拒绝带损坏外键继续启动写入。
        }
        await NoteSyncStore.install(db);
        await CloudOutbox.install(db);
        await _repairCoreIndexes(db);
      },
    );
  }

  /// 仅升级导入暂存的用户库，生产文件在此阶段完全不动。
  Future<void> prepareImportedDatabase(String path) async {
    // 暂存用户库允许 SQLite 创建 WAL sidecar；只读打开 WAL 快照在部分宿主会失败。
    var db = await openDatabase(path, singleInstance: false);
    try {
      final version =
          Sqflite.firstIntValue(await db.rawQuery('PRAGMA user_version')) ?? 0;
      if (version < 1 || version > schemaVersion) {
        throw const FormatException('不支持的做题记录数据库版本');
      }
      await _validateImportedDatabase(db);
    } finally {
      await db.close();
    }
    db = await _openUserDatabase(path);
    try {
      await _validateImportedDatabase(db);
      if ((await db.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
        throw const FormatException('做题记录数据库存在无效关联');
      }
      final checkpoint = await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      if (checkpoint.first.values.first != 0) throw StateError('暂存用户库日志未完成落盘');
    } finally {
      await db.close();
    }
  }

  /// 替换维护区中激活已验证的新用户库；日志仍在，开库失败可回滚。
  Future<void> activateImportedDatabase(String path) async {
    if (_database?.isOpen == true) throw StateError('替换前必须关闭用户库');
    _database = CoordinatedUserDatabase(await _openUserDatabase(path));
  }

  Future<void> _validateImportedDatabase(Database db) async {
    final integrity = await db.rawQuery('PRAGMA integrity_check');
    if (integrity.length != 1 || integrity.single.values.single != 'ok') {
      throw const FormatException('做题记录数据库完整性检查失败');
    }
    for (final entry in const <String, Set<String>>{
      'Question': {'id', 'status', 'user_answer', 'collection', 'cut_question'},
      'Activities': {'id', 'title', 'timestamp'},
      'Notes': {'id', 'question_id', 'content', 'imgs', 'timestamp'},
    }.entries) {
      final columns = await _columns(db, entry.key);
      if (!columns.toSet().containsAll(entry.value)) {
        throw FormatException('做题记录数据库缺少 ${entry.key} 字段');
      }
    }
    final pk = (await db.rawQuery(
      'PRAGMA table_info(Question)',
    )).where((r) => (r['pk'] as int) > 0).toList();
    if (pk.length != 1 || pk.single['name'] != 'id') {
      throw const FormatException('题目状态必须使用全局单列 id 主键');
    }
  }

  /// 关闭并释放当前用户库连接（置空缓存）。
  ///
  /// 用于「做题记录导入（替换）」：替换 `user_data.sqlite` 文件前必须关闭
  /// 连接，让 WAL/journal 落盘，避免覆盖时文件被占用或数据不完整。
  /// 关闭后下次访问 `database` 会自动重新打开。
  Future<void> close() => UserDatabaseCoordinator.instance.run(() async {
    final db = _database;
    if (db != null && db.isOpen) await db.close();
    _database = null;
  });

  @visibleForTesting
  static void setDatabaseForTesting(Database? db) {
    _database = db;
  }

  @visibleForTesting
  Future<void> upgradeForTesting(
    Database db,
    int oldVersion, {
    int newVersion = 15,
  }) => _onUpgrade(db, oldVersion, newVersion);

  @visibleForTesting
  Future<void> createSpacedRepetitionTablesForTesting(DatabaseExecutor db) =>
      _createSpacedRepetitionTables(db);

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    await db.transaction((txn) async {
      if (oldVersion < 2) {
        await _migrateStatisticsTables(txn);
        await _createQuestionBankTable(txn);
      }
      if (oldVersion < 3) {
        final columns = await _columns(txn, 'Activities');
        for (final column in const [
          'bank_id',
          'question_id',
          'identity_id',
          'subject_id',
          'chapter_id',
          'is_right',
        ]) {
          if (!columns.contains(column)) {
            await txn.execute('ALTER TABLE Activities ADD COLUMN $column TEXT');
          }
        }
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_activity_bank ON Activities(bank_id)',
        );
      }
      if (oldVersion < 4) {
        final columns = await _columns(txn, 'QuestionBank');
        if (!columns.contains('update_enabled')) {
          await txn.execute(
            'ALTER TABLE QuestionBank ADD COLUMN update_enabled INTEGER NOT NULL DEFAULT 1',
          );
        }
      }
      if (oldVersion < 5) {
        final activityColumns = await _columns(txn, 'Activities');
        if (!activityColumns.contains('duration')) {
          await txn.execute(
            'ALTER TABLE Activities ADD COLUMN duration INTEGER NOT NULL DEFAULT 0',
          );
        }
        // 为刷题统计提供快速按时间+题库聚合的索引。
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_activity_time_bank '
          'ON Activities(bank_id, timestamp)',
        );
      }
      if (oldVersion < 6) {
        // 清洗历史 cut_question 状态，统一为 '1' (已斩) 和 '0' (未斩)
        await txn.execute(
          "UPDATE Question SET cut_question = '1' WHERE cut_question = 'cutted'",
        );
        await txn.execute(
          "UPDATE Question SET cut_question = '0' WHERE cut_question = '' OR cut_question IS NULL",
        );
      }
      if (oldVersion < 7) {
        final questionColumns = await _columns(txn, 'Question');
        if (!questionColumns.contains('updated_at')) {
          await txn.execute(
            'ALTER TABLE Question ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
          );
        }
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_question_updated ON Question(updated_at)',
        );
      }
      if (oldVersion < 8) {
        final noteColumns = await _columns(txn, 'Notes');
        if (!noteColumns.contains('remote_id')) {
          await txn.execute('ALTER TABLE Notes ADD COLUMN remote_id TEXT');
        }
        if (!noteColumns.contains('updated_at')) {
          await txn.execute(
            'ALTER TABLE Notes ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (!noteColumns.contains('sync_status')) {
          await txn.execute(
            'ALTER TABLE Notes ADD COLUMN sync_status INTEGER NOT NULL DEFAULT 0',
          );
        }
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_notes_question ON Notes(question_id)',
        );
        await txn.execute('''
          CREATE TABLE IF NOT EXISTS NoteSyncQueue (
            id TEXT PRIMARY KEY,
            action TEXT NOT NULL,
            note_id TEXT,
            question_id TEXT NOT NULL,
            payload TEXT,
            retry_count INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            last_error TEXT
          )
        ''');
      }
      if (oldVersion < 9) {
        await txn.execute('''
          CREATE TABLE IF NOT EXISTS YkbSyncQueue (
            id TEXT PRIMARY KEY,
            type TEXT NOT NULL,
            item_id TEXT,
            payload TEXT NOT NULL,
            retry_count INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            last_error TEXT
          )
        ''');
      }
      if (oldVersion < 10) {
        final noteCols = await _columns(txn, 'NoteSyncQueue');
        if (!noteCols.contains('last_response')) {
          await txn.execute(
            'ALTER TABLE NoteSyncQueue ADD COLUMN last_response TEXT',
          );
        }
        final ykbCols = await _columns(txn, 'YkbSyncQueue');
        if (!ykbCols.contains('last_response')) {
          await txn.execute(
            'ALTER TABLE YkbSyncQueue ADD COLUMN last_response TEXT',
          );
        }
      }
      if (oldVersion < 11) {
        await _createBankSmartSyncTables(txn);
      }
      if (oldVersion < 12) {
        await _createBankHistoryTable(txn);
      }
      if (oldVersion < 13) {
        await _createBankContentStateTable(txn);
      }
      if (oldVersion < 14) {
        await _createSpacedRepetitionTables(txn);
      }
      if (oldVersion < 15) {
        await _upgradeReviewPlansV15(txn);
      }
      if (oldVersion < 16 && newVersion >= 16) {
        await CloudOutbox.install(txn);
      }
      if (oldVersion < 17 && newVersion >= 17) {
        await DurableSyncQueue.install(txn);
      }
      if (oldVersion < 18 && newVersion >= 18) {
        await NoteSyncStore.install(txn);
      }
      if (oldVersion < 19 && newVersion >= 19) {
        await txn.execute(
          'CREATE TABLE IF NOT EXISTS QuestionTestTime(question_id TEXT PRIMARY KEY, duration_ms INTEGER NOT NULL DEFAULT 0)',
        );
      }
      if (oldVersion < 20 && newVersion >= 20) {
        await QuestionProjection.install(txn);
      }
      if (oldVersion < 21 && newVersion >= 21) {
        await ReviewEvents.install(txn);
        await ReviewEvents.migrateLegacyActivities(txn);
      }
      if (oldVersion < 22 && newVersion >= 22) await ReviewEvents.install(txn);
      if (oldVersion < 23 && newVersion >= 23) await ReviewEvents.install(txn);
      if (oldVersion < 24 && newVersion >= 24) await CloudOutbox.install(txn);
      if (oldVersion < 25 && newVersion >= 25) await AiSearchStore.install(txn);
      if (oldVersion < 26 && newVersion >= 26) {
        final columns = await _columns(txn, 'YkbBankSyncState');
        if (columns.isNotEmpty && !columns.contains('manifest_cursor')) {
          await txn.execute(
            'ALTER TABLE YkbBankSyncState ADD COLUMN manifest_cursor INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (columns.isNotEmpty && !columns.contains('manifest_partial_json')) {
          await txn.execute(
            'ALTER TABLE YkbBankSyncState ADD COLUMN manifest_partial_json TEXT',
          );
        }
        if (columns.isNotEmpty &&
            !columns.contains('manifest_cursor_identity')) {
          await txn.execute(
            'ALTER TABLE YkbBankSyncState ADD COLUMN manifest_cursor_identity TEXT',
          );
        }
      }
      await _createMigrationStateTable(txn);
    });
  }

  Future<void> _upgradeReviewPlansV15(DatabaseExecutor db) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='ReviewPlans'",
    );
    if (tables.isEmpty) return;

    final columns = await _columns(db, 'ReviewPlans');
    if (!columns.contains('source_types')) {
      await db.execute(
        "ALTER TABLE ReviewPlans ADD COLUMN source_types TEXT DEFAULT 'wrong,collected,note'",
      );
    }
    if (!columns.contains('covered_subjects')) {
      await db.execute(
        "ALTER TABLE ReviewPlans ADD COLUMN covered_subjects TEXT DEFAULT ''",
      );
    }
  }

  /// 自愈修复 CustomFlashcards 缺失的 question_id 字段
  Future<void> _repairCustomFlashcards(DatabaseExecutor db) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='CustomFlashcards'",
    );
    if (tables.isEmpty) return;

    final columns = await _columns(db, 'CustomFlashcards');
    if (!columns.contains('question_id')) {
      await db.execute(
        'ALTER TABLE CustomFlashcards ADD COLUMN question_id TEXT',
      );
    }
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_custom_flashcards_qid ON CustomFlashcards(question_id)',
    );
  }

  /// 自愈修复 Notes 表历史外键误指向 questions(id) 的问题
  Future<void> _repairNotesForeignKey(Database db) async {
    final res = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type='table' AND name='Notes'",
    );
    if (res.isEmpty) return;
    final sql = res.first['sql'] as String? ?? '';
    if (RegExp(
      r'REFERENCES\s+questions\s*\(',
      caseSensitive: false,
    ).hasMatch(sql)) {
      debugPrint('[UserDBHelper] 检测到 Notes 表外键指向不存在的 questions 表，自动迁移修复...');
      final original =
          Sqflite.firstIntValue(await db.rawQuery('PRAGMA foreign_keys')) ?? 0;
      await db.rawQuery('PRAGMA foreign_keys = OFF');
      try {
        await db.transaction((txn) async {
          await txn.execute('''
          CREATE TABLE Notes_new (
            id TEXT PRIMARY KEY,
            remote_id TEXT,
            question_id TEXT NOT NULL,
            content TEXT NOT NULL,
            imgs TEXT NOT NULL DEFAULT '[]',
            timestamp INTEGER NOT NULL,
            updated_at INTEGER NOT NULL DEFAULT 0,
            sync_status INTEGER NOT NULL DEFAULT 0,
            revision INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY (question_id) REFERENCES Question(id)
          )
        ''');
          final oldColumns = await _columns(txn, 'Notes');
          final selectCols = [
            'id',
            if (oldColumns.contains('remote_id'))
              'remote_id'
            else
              'NULL AS remote_id',
            'question_id',
            'content',
            'imgs',
            'timestamp',
            if (oldColumns.contains('updated_at'))
              'updated_at'
            else
              '0 AS updated_at',
            if (oldColumns.contains('sync_status'))
              'sync_status'
            else
              '0 AS sync_status',
            if (oldColumns.contains('revision'))
              'revision'
            else
              '0 AS revision',
          ];
          // 保证旧笔记对应的题目在 Question 表中存在，防止外键检查报错
          await txn.execute('''
          INSERT OR IGNORE INTO Question (id, chapter_id, chapter_parent_id, updated_at)
          SELECT DISTINCT question_id, '', '', 0 FROM Notes WHERE question_id NOT IN (SELECT id FROM Question)
        ''');
          await txn.execute(
            'INSERT INTO Notes_new (id, remote_id, question_id, content, imgs, timestamp, updated_at, sync_status, revision) '
            'SELECT ${selectCols.join(", ")} FROM Notes',
          );
          await txn.execute('DROP TABLE Notes');
          await txn.execute('ALTER TABLE Notes_new RENAME TO Notes');
          await txn.execute(
            'CREATE INDEX IF NOT EXISTS idx_notes_question ON Notes(question_id)',
          );
        });
      } finally {
        await db.rawQuery(
          'PRAGMA foreign_keys = ${original == 1 ? 'ON' : 'OFF'}',
        );
      }
      debugPrint('[UserDBHelper] Notes 表外键修复完成！');
    }
  }

  @visibleForTesting
  Future<void> repairDatabaseForTesting(Database db) async {
    await _repairCustomFlashcards(db);
    await _repairNotesForeignKey(db);
    await _repairCoreIndexes(db);
  }

  /// 索引自愈与增列独立，版本号正确但索引丢失的库也能恢复查询路径。
  Future<void> _repairCoreIndexes(DatabaseExecutor db) async {
    for (final entry in const <String, String>{
      'idx_question_updated': 'Question(updated_at)',
      'idx_activity_bank': 'Activities(bank_id)',
      'idx_activity_time_bank': 'Activities(bank_id,timestamp)',
      'idx_activity_qid_title': 'Activities(question_id,title)',
      'idx_notes_question': 'Notes(question_id)',
      'idx_question_relations_chapter': 'QuestionRelations(bank_id,chapter_id)',
    }.entries) {
      final table = entry.value.split('(').first;
      final columns = entry.value
          .split('(')
          .last
          .replaceAll(')', '')
          .split(',');
      final existing = (await _columns(db, table)).toSet();
      if (existing.containsAll(columns)) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS ${entry.key} ON ${entry.value}',
        );
      }
    }
  }

  /// 医考帮题库「智能增量同步」状态表（v11）。
  ///
  /// 只记录同步游标/哈希/远端章节到本地章节的映射，不改变题库内容表。
  Future<void> _createBankSmartSyncTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS YkbBankSyncState (
        bank_id TEXT PRIMARY KEY,
        manifest_hash TEXT NOT NULL DEFAULT '',
        manifest_fetched_at INTEGER NOT NULL DEFAULT 0,
        manifest_json TEXT,
        manifest_cursor INTEGER NOT NULL DEFAULT 0,
        manifest_partial_json TEXT,
        manifest_cursor_identity TEXT,
        pending_json TEXT,
        last_sync_at INTEGER NOT NULL DEFAULT 0,
        last_success_at INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER NOT NULL DEFAULT 0,
        failure_count INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        last_bank_hash TEXT NOT NULL DEFAULT '',
        installed_at INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS YkbBankChapterState (
        bank_id TEXT NOT NULL,
        remote_chapter_id TEXT NOT NULL,
        remote_identity_id TEXT NOT NULL DEFAULT '',
        remote_subject_id TEXT NOT NULL DEFAULT '',
        remote_title TEXT NOT NULL DEFAULT '',
        remote_count INTEGER NOT NULL DEFAULT 0,
        remote_updated_at TEXT NOT NULL DEFAULT '',
        remote_hash TEXT NOT NULL DEFAULT '',
        local_chapter_id TEXT NOT NULL DEFAULT '',
        local_subject_id TEXT NOT NULL DEFAULT '',
        local_title TEXT NOT NULL DEFAULT '',
        match_method TEXT NOT NULL DEFAULT '',
        extra_count INTEGER NOT NULL DEFAULT 0,
        last_synced_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (bank_id, remote_chapter_id)
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_ykb_bank_chapter_state_local
        ON YkbBankChapterState(bank_id, local_chapter_id)
    ''');
  }

  Future<void> _createBankContentStateTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS BankContentState (
        bank_id TEXT PRIMARY KEY, source_id TEXT NOT NULL DEFAULT '',
        base_version TEXT NOT NULL DEFAULT '', base_release TEXT NOT NULL DEFAULT '',
        base_hash TEXT NOT NULL DEFAULT '', local_revision INTEGER NOT NULL DEFAULT 0,
        installed_hash TEXT NOT NULL DEFAULT ''
      )
    ''');
  }

  Future<void> _createBankHistoryTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS BankHistory (
        id TEXT PRIMARY KEY, bank_id TEXT NOT NULL,
        timestamp INTEGER NOT NULL, action TEXT NOT NULL,
        version TEXT NOT NULL, added INTEGER NOT NULL DEFAULT 0,
        question_count INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_bank_history ON BankHistory(bank_id, timestamp)',
    );
  }

  Future<List<String>> _columns(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.map((row) => row['name'] as String).toList();
  }

  Future<void> _createQuestionBankTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS QuestionBank (
        bank_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        version TEXT NOT NULL DEFAULT '0.0.0',
        schema_version INTEGER NOT NULL DEFAULT 0,
        local_path TEXT NOT NULL DEFAULT '',
        content_hash TEXT NOT NULL DEFAULT '',
        size INTEGER NOT NULL DEFAULT 0,
        enabled INTEGER NOT NULL DEFAULT 1,
        built_in INTEGER NOT NULL DEFAULT 0,
        update_enabled INTEGER NOT NULL DEFAULT 1,
        install_state TEXT NOT NULL DEFAULT 'available',
        remote_url TEXT,
        identity_id TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  Future<void> _createMigrationStateTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS MigrationState (
        migration_id TEXT PRIMARY KEY,
        from_version INTEGER NOT NULL,
        to_version INTEGER NOT NULL,
        state TEXT NOT NULL,
        started_at INTEGER NOT NULL,
        finished_at INTEGER NOT NULL DEFAULT 0,
        error TEXT NOT NULL DEFAULT ''
      )
    ''');
  }

  Future<void> _createSpacedRepetitionTables(DatabaseExecutor db) async {
    await ReviewEvents.install(db);
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ReviewPlans (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        target_type TEXT NOT NULL DEFAULT 'all',
        bank_id TEXT,
        identity_id TEXT,
        subject_id TEXT,
        source_types TEXT DEFAULT 'wrong,collected,note',
        covered_subjects TEXT DEFAULT '',
        daily_new_target INTEGER NOT NULL DEFAULT 20,
        daily_review_limit INTEGER NOT NULL DEFAULT 50,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    // 兼容可能已创建旧版 ReviewPlans 的数据库，安全追加字段
    try {
      await db.execute(
        "ALTER TABLE ReviewPlans ADD COLUMN source_types TEXT DEFAULT 'wrong,collected,note'",
      );
    } catch (_) {}
    try {
      await db.execute(
        "ALTER TABLE ReviewPlans ADD COLUMN covered_subjects TEXT DEFAULT ''",
      );
    } catch (_) {}
    try {
      await db.execute(
        "ALTER TABLE CustomFlashcards ADD COLUMN question_id TEXT",
      );
    } catch (_) {}

    await db.execute('''
      CREATE TABLE IF NOT EXISTS SpacedReviewItem (
        item_id TEXT PRIMARY KEY,
        item_type TEXT NOT NULL DEFAULT 'question',
        plan_id TEXT,
        state INTEGER NOT NULL DEFAULT 0,
        reps INTEGER NOT NULL DEFAULT 0,
        lapses INTEGER NOT NULL DEFAULT 0,
        interval INTEGER NOT NULL DEFAULT 0,
        ease_factor REAL NOT NULL DEFAULT 2.5,
        due_date INTEGER NOT NULL DEFAULT 0,
        last_review_at INTEGER NOT NULL DEFAULT 0,
        last_rating INTEGER NOT NULL DEFAULT 0,
        extra TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS CustomFlashcards (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL DEFAULT '',
        front TEXT NOT NULL,
        back TEXT NOT NULL,
        question_id TEXT,
        tags TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_custom_flashcards_qid
        ON CustomFlashcards(question_id)
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_spaced_review_due
        ON SpacedReviewItem(due_date, state)
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_spaced_review_plan
        ON SpacedReviewItem(plan_id)
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_spaced_review_type
        ON SpacedReviewItem(item_type)
    ''');
  }

  Future<void> _migrateStatisticsTables(DatabaseExecutor db) async {
    final subjectColumns = await _columns(db, 'IdentitySubject');
    if (!subjectColumns.contains('bank_id')) {
      await db.execute(
        'ALTER TABLE IdentitySubject RENAME TO IdentitySubject_legacy',
      );
      await db.execute('''
        CREATE TABLE IdentitySubject (
          bank_id TEXT NOT NULL,
          identity_id TEXT NOT NULL,
          subject_id TEXT NOT NULL,
          correct INTEGER DEFAULT 0 NOT NULL,
          incorrect INTEGER DEFAULT 0 NOT NULL,
          selected INTEGER DEFAULT 0 NOT NULL,
          PRIMARY KEY (bank_id, identity_id, subject_id)
        )
      ''');
      await db.execute('''
        INSERT OR IGNORE INTO IdentitySubject
          (bank_id, identity_id, subject_id, correct, incorrect, selected)
        SELECT CASE identity_id
          WHEN '30401' THEN 'dental_final'
          WHEN '20101' THEN 'clinical_final'
          WHEN '11070' THEN 'nursing_final'
          ELSE 'legacy_combined' END,
          identity_id, subject_id, correct, incorrect, selected
        FROM IdentitySubject_legacy
      ''');
      await db.execute('DROP TABLE IdentitySubject_legacy');
    }

    final chapterColumns = await _columns(db, 'IdentityChapter');
    if (!chapterColumns.contains('bank_id')) {
      await db.execute(
        'ALTER TABLE IdentityChapter RENAME TO IdentityChapter_legacy',
      );
      await db.execute('''
        CREATE TABLE IdentityChapter (
          bank_id TEXT NOT NULL,
          identity_id TEXT NOT NULL,
          subject_id TEXT NOT NULL,
          chapter_id TEXT NOT NULL,
          correct INTEGER DEFAULT 0 NOT NULL,
          incorrect INTEGER DEFAULT 0 NOT NULL,
          PRIMARY KEY (bank_id, identity_id, subject_id, chapter_id)
        )
      ''');
      await db.execute('''
        INSERT OR IGNORE INTO IdentityChapter
          (bank_id, identity_id, subject_id, chapter_id, correct, incorrect)
        SELECT CASE identity_id
          WHEN '30401' THEN 'dental_final'
          WHEN '20101' THEN 'clinical_final'
          WHEN '11070' THEN 'nursing_final'
          ELSE 'legacy_combined' END,
          identity_id, subject_id, chapter_id, correct, incorrect
        FROM IdentityChapter_legacy
      ''');
      await db.execute('DROP TABLE IdentityChapter_legacy');
    }
  }

  /// 检查数据库完整性
  Future<void> checkDatabaseIntegrity([Database? db]) async {
    final database = db ?? _database;
    if (database == null) {
      debugPrint('User data 数据库尚未初始化，跳过完整性检查');
      return;
    }

    try {
      final result = await database.rawQuery('PRAGMA integrity_check;');
      final checkResult = result.first.values.first;
      if (checkResult != 'ok') {
        debugPrint('❌ User data 数据库完整性检查失败: $checkResult');
        // 你可以选择在这里抛出异常或自动备份、恢复等
      } else {
        debugPrint('✅ User data 数据库完整性良好');
      }
    } catch (e) {
      debugPrint('⚠️ User data 执行完整性检查出错: $e');
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await AiSearchStore.install(db);
    debugPrint("初始化用户数据库...");
    await db.execute('''
    CREATE TABLE IF NOT EXISTS IdentitySubject (
        bank_id TEXT NOT NULL,
        identity_id TEXT,
        subject_id TEXT,
        correct INTEGER DEFAULT 0 NOT NULL,
        incorrect INTEGER DEFAULT 0 NOT NULL,
        selected INTEGER DEFAULT 0 NOT NULL,
        PRIMARY KEY (bank_id, identity_id, subject_id)
    )
    ''');

    // IdentityChapter 的主键不完整
    // 如果同一个 chapter_id 能出现在不同 subject 下 → 数据一定错
    // 正确设计应是：PRIMARY KEY (identity_id, subject_id, chapter_id)
    await db.execute('''
    CREATE TABLE IF NOT EXISTS IdentityChapter (
        bank_id TEXT NOT NULL,
        identity_id TEXT,
        subject_id TEXT,
        chapter_id TEXT,
        correct INTEGER DEFAULT 0 NOT NULL,
        incorrect INTEGER DEFAULT 0 NOT NULL,
        PRIMARY KEY (bank_id, identity_id, subject_id, chapter_id)
    )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS Question (
        id TEXT PRIMARY KEY,
        chapter_id TEXT,
        chapter_parent_id TEXT,
        cut_question TEXT DEFAULT '0' NOT NULL,
        user_answer TEXT DEFAULT "" NOT NULL,
        status INTEGER DEFAULT 0 NOT NULL,
        collection INTEGER DEFAULT 0 NOT NULL,
        updated_at INTEGER DEFAULT 0 NOT NULL
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_question_updated
        ON Question(updated_at);
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS Notes (
        id TEXT PRIMARY KEY,
        remote_id TEXT,
        question_id TEXT NOT NULL,
        content TEXT NOT NULL,
        imgs TEXT NOT NULL DEFAULT '[]',
        timestamp INTEGER NOT NULL,
        updated_at INTEGER NOT NULL DEFAULT 0,
        sync_status INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (question_id) REFERENCES Question(id)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_notes_question
        ON Notes(question_id);
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS SavedComments (
        id TEXT PRIMARY KEY,
        comment_id TEXT NOT NULL,
        question_id TEXT NOT NULL,
        category TEXT NOT NULL,
        user_id TEXT NOT NULL DEFAULT '',
        nickname TEXT NOT NULL DEFAULT '',
        avatar TEXT NOT NULL DEFAULT '',
        school TEXT NOT NULL DEFAULT '',
        content TEXT NOT NULL DEFAULT '',
        praise_num INTEGER NOT NULL DEFAULT 0,
        oppose_num INTEGER NOT NULL DEFAULT 0,
        replies INTEGER NOT NULL DEFAULT 0,
        floor_num TEXT NOT NULL DEFAULT '1',
        ctime TEXT NOT NULL DEFAULT '',
        img_watermark TEXT NOT NULL DEFAULT '',
        reply_json TEXT NOT NULL DEFAULT '[]',
        timestamp INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL DEFAULT 0,
        sync_status INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_saved_comments_question_cat
        ON SavedComments(question_id, category);
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_saved_comments_cat_time
        ON SavedComments(category, timestamp DESC);
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS NoteSyncQueue (
        id TEXT PRIMARY KEY,
        action TEXT NOT NULL,
        note_id TEXT,
        question_id TEXT NOT NULL,
        payload TEXT,
        retry_count INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        last_error TEXT,
        last_response TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS YkbSyncQueue (
        id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        item_id TEXT,
        payload TEXT NOT NULL,
        retry_count INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        last_error TEXT,
        last_response TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS Activities (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        description TEXT NOT NULL,
        timestamp INTEGER NOT NULL,
        bank_id TEXT,
        question_id TEXT,
        identity_id TEXT,
        subject_id TEXT,
        chapter_id TEXT,
        is_right TEXT,
        duration INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await _createQuestionBankTable(db);
    await _createBankSmartSyncTables(db);
    await _createBankHistoryTable(db);
    await _createBankContentStateTable(db);
    await _createMigrationStateTable(db);
    await _createSpacedRepetitionTables(db);
    await CloudOutbox.install(db);
    await DurableSyncQueue.install(db);
    await NoteSyncStore.install(db);
    await db.execute(
      'CREATE TABLE IF NOT EXISTS QuestionTestTime(question_id TEXT PRIMARY KEY, duration_ms INTEGER NOT NULL DEFAULT 0)',
    );

    await QuestionProjection.install(db);

    // 给 Question 表按 chapter_id 建表
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_question_chapter
        ON Question(chapter_id);
    ''');

    // 给 Question 表按 chapter_parent_id（subject）建表
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_question_subject
        ON Question(chapter_parent_id);
    ''');

    // （可选）给 Question.status 建表，视你的查询频率决定
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_question_status
        ON Question(status);
    ''');

    // 为刷题统计提供快速按时间+题库聚合的索引。
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_activity_time_bank
        ON Activities(bank_id, timestamp);
    ''');

    debugPrint("用户数据库初始化完成～");
  }

  // Insert data into table
  Future<int> insert(String table, Map<String, dynamic> data) async {
    final db = await database;
    return await db.insert(table, data);
  }

  // Get all records from a table
  Future<List<Map<String, dynamic>>> getAll(String table) async {
    final db = await database;
    return await db.query(table);
  }

  // Get records by condition
  Future<List<Map<String, dynamic>>> getByCondition(
    String table,
    String condition,
    List<dynamic> args,
  ) async {
    final db = await database;
    return await db.query(table, where: condition, whereArgs: args);
  }

  Future<List<Map<String, dynamic>>> getByRawQuery(
    String sql,
    List<dynamic> arguments,
  ) async {
    final db = await database; // 你已经初始化好的数据库
    return await db.rawQuery(sql, arguments);
  }

  Future<int> getCountByCondition(
    String table,
    String condition,
    List<dynamic> args,
  ) async {
    final db = await database;
    // 使用rawQuery来查询符合条件的记录数
    final count = await db.rawQuery(
      'SELECT COUNT(*) FROM $table WHERE $condition',
      args,
    );
    // 返回查询结果中的第一个值
    return Sqflite.firstIntValue(count) ?? 0;
  }

  // Update a record
  Future<int> update(
    String table,
    Map<String, dynamic> data,
    String condition,
    List<dynamic> args,
  ) async {
    final db = await database;
    return await db.update(table, data, where: condition, whereArgs: args);
  }

  // Delete a record
  Future<int> delete(String table, String condition, List<dynamic> args) async {
    final db = await database;
    return await db.delete(table, where: condition, whereArgs: args);
  }

  Future<bool> isTableEmpty(String table) async {
    final db = await database;
    final List<Map<String, dynamic>> result = await db.query(table, limit: 1);
    return result.isEmpty;
  }
}
