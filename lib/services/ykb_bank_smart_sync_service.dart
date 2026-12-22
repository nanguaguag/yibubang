import 'bank_sync_staging.dart';
import 'sync_cancellation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../common/request.dart';
import '../db/database_helper.dart';
import '../db/question_bank_manager.dart';
import '../models/question_bank.dart';
import '../models/bank_progress.dart';
import 'bank_creation_service.dart';
import 'question_bank_file_service.dart';
import 'sync_debug_log.dart';
import '../repositories/question_bank_repository.dart';
import 'ykb_bank_sync_service.dart';

/// 一次「智能增量同步」的结果。
class YkbBankSmartSyncResult {
  final bool installed;
  final bool directoryPending;
  final int manifestChapters;
  final int queuedChapters;
  final int processedChapters;
  final int fetchedChapters;
  final int restrictedChapters;
  final int addedQuestions;
  final int updatedQuestions;
  final int extraLocalQuestions;
  final int remainingChapters;
  final int requestsUsed;
  final int elapsedMs;
  final String? error;
  final int? retryAfterMs;
  final bool permanentStop;

  const YkbBankSmartSyncResult({
    this.installed = false,
    this.directoryPending = false,
    this.manifestChapters = 0,
    this.queuedChapters = 0,
    this.processedChapters = 0,
    this.fetchedChapters = 0,
    this.restrictedChapters = 0,
    this.addedQuestions = 0,
    this.updatedQuestions = 0,
    this.extraLocalQuestions = 0,
    this.remainingChapters = 0,
    this.requestsUsed = 0,
    this.elapsedMs = 0,
    this.error,
    this.retryAfterMs,
    this.permanentStop = false,
  });

  bool get isSuccess => error == null;

  String get summary {
    if (error != null) return '智能同步暂停：$error';
    if (directoryPending) return '已保存目录进度，下次同步会继续检查';
    final restrictedText = restrictedChapters > 0
        ? '，跳过 $restrictedChapters 章无权限'
        : '';
    if (!installed && remainingChapters > 0) {
      return '本批已处理 $processedChapters 章$restrictedText，剩余 $remainingChapters 章待续传';
    }
    if (!installed) {
      return '检查 $manifestChapters 章，暂无需更新的题库内容$restrictedText'
          '（剩余 $remainingChapters 章，${elapsedMs}ms）';
    }
    return '题库已更新：新增 $addedQuestions 题、更新 $updatedQuestions 题，'
        '保留本地额外 $extraLocalQuestions 题$restrictedText；'
        '本次 $processedChapters 章，剩余 $remainingChapters 章后台继续';
  }
}

/// 医考帮题库「智能增量同步」。
///
/// 设计要点：
/// 1. 先拉身份树 + 章节目录（少量请求），用远端章节的 count/updated_at 与本地状态比对，
///    只把变化的章节排队，不再每次全量拉 1000+ 章。
/// 2. 本地题库是旧版章节结构，远端章节 ID 会漂移（例如本地 45011=心血管，远端 45011=肾）。
///    因此绝不按章节 ID 直接覆盖：先按「同 ID + 标题」「归一化标题」「同科目模糊标题」
///    「题目 ID 重合度」做语义映射，映射不到的题会落到新章节，避免把不同章节混在一起。
/// 3. 只增不删：本地已有题目/作答进度不会被远端覆盖或删除；远端新题补入，
///    远端内容变化的同 ID 题更新内容字段。章节可能有「官方 N 题 + 本地额外 M 题」。
/// 4. 多批复用私有 staging；章节内容与恢复日志原子提交，最终安装前独立全量校验一次。
///    `QuestionBankRepository.importFile` 做 SHA-256 校验、备份和原子替换。
/// 5. 完整队列持久化在用户库；暂存章节只有在安装事务提交时才标记已同步，
///    累计全部受影响章节刷新投影；请求带随机抖动和每轮预算，失败指数退避。
class YkbBankSmartSyncService {
  static final YkbBankSmartSyncService instance =
      YkbBankSmartSyncService._internal();
  YkbBankSmartSyncService._internal();

  static const String keyEnabled = 'sync_bank_smart_enabled';
  static const _restrictedRetryMs = 7 * 24 * 60 * 60 * 1000;
  static const int _pendingTtlMs = 24 * 60 * 60 * 1000;
  static const int _defaultMaxChapters = 12;
  static const int _maxRequestsPerRun = 28;
  static const int _minRequestGapMs = 1200;
  static const int _maxRequestGapMs = 3200;

  bool _running = false;
  int _requestsUsed = 0;

  static String _subjectPreference(String bankId) =>
      'smart_bank_subject_$bankId';

  String? subjectScope(SharedPreferences prefs, String bankId) =>
      prefs.getString(_subjectPreference(bankId));

  Future<void> setSubjectScope(
    SharedPreferences prefs,
    String bankId,
    String? subjectId,
  ) async {
    SyncCancellation.settingDisabled(keyEnabled);
    final key = _subjectPreference(bankId);
    if (subjectId == null) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, subjectId);
    }
  }

  Future<List<({String id, String name})>> subjectOptions(
    QuestionBank bank,
  ) async {
    if (QuestionBankDefaults.byId(bank.bankId) == null ||
        await _usesCompleteTree(bank)) {
      return const [];
    }
    final db = await QuestionBankDatabaseManager().openBank(bank.bankId);
    final rows = await db.rawQuery(
      'SELECT DISTINCT s.id, s.name FROM Subject s '
      'JOIN IdentitySubject i ON i.subject_id = s.id '
      'WHERE i.identity_id = ? ORDER BY s.name, s.id',
      [bank.identityId],
    );
    return [
      for (final row in rows)
        (id: row['id'].toString(), name: row['name'].toString()),
    ];
  }

  Future<bool> _usesCompleteTree(QuestionBank bank) async {
    if (bank.bankId.startsWith('custom_')) return true;
    if (bank.bankId == 'legacy_combined') return false;
    final db = await QuestionBankDatabaseManager().openBank(bank.bankId);
    final rows = await db.query('BankMeta', limit: 1);
    return rows.firstOrNull?['source'] == 'ykb-created';
  }

  @visibleForTesting
  String contentHashForTesting(Map<String, dynamic> row) => _rowHash(row);

  @visibleForTesting
  List<Map<String, dynamic>> pendingForTesting(String raw) => _decodePending(
    _encodePending(_decodePending(raw)),
  ).map((chapter) => chapter.toJson()).toList();

  @visibleForTesting
  List<Map<String, dynamic>> pendingForRunTesting(
    String raw,
    int fetchedAt,
    int nowMs,
  ) => _pendingForRun(
    raw,
    fetchedAt,
    nowMs,
  ).map((chapter) => chapter.toJson()).toList();

  @visibleForTesting
  List<String> subjectChaptersForTesting(
    List<Map<String, dynamic>> remote, {
    required String subjectId,
    required String subjectName,
  }) => _subjectLeaves(
    remote.map(_RemoteChapter.fromJson),
    _LocalSubject(id: subjectId, name: subjectName),
  ).map((chapter) => chapter.id).toList();

  @visibleForTesting
  Future<Map<String, String>> mappingForTesting({
    required Database db,
    required Map<String, dynamic> remote,
    required List<Map<String, dynamic>> local,
    List<Map<String, dynamic>> questions = const [],
    Map<String, dynamic>? state,
    String? subjectId,
  }) async {
    final chapters = <String, _LocalChapter>{};
    for (final row in local) {
      final id = row['id'].toString();
      final name = row['name'].toString();
      chapters[id] = _LocalChapter(
        id: id,
        name: name,
        subjectId: row['subjectId']?.toString() ?? '',
        total: (row['total'] as num?)?.toInt() ?? 0,
        norm: _normTitle(name),
      );
    }
    final mapping = await _resolveMapping(
      _RemoteChapter.fromJson(remote),
      questions,
      state,
      chapters,
      {},
      db,
      'bank',
      scope: subjectId == null ? null : _LocalSubject(id: subjectId, name: ''),
    );
    return {'id': mapping.localChapterId, 'method': mapping.method};
  }

  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(keyEnabled)) {
      return prefs.getBool(keyEnabled) ?? true;
    }
    return true;
  }

  /// 执行一批智能增量同步。
  ///
  /// [manual]：手动触发时忽略开关/自动退避，并允许多处理一些章节。
  /// [maxChapters]：本次最多处理多少章（默认自动 12，手动 12）。
  /// [deferInstallIfMore]：后台静默分批时为 true，若仍有剩余章节则将本批增量
  /// 追加至持久化暂存库而暂缓整库替换，待最后一批或手动同步时统一安装一次。
  Future<YkbBankSmartSyncResult> run({
    QuestionBank? bank,
    bool manual = false,
    int? maxChapters,
    bool deferInstallIfMore = false,
    void Function(BankProgress)? onProgress,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final active = prefs.getString('activeBankId');
    final scopeBank = bank?.bankId ?? active ?? '';
    final initialScope = subjectScope(prefs, scopeBank);
    final task = SyncCancellation(
      settings: manual ? {} : {keyEnabled},
      stillValid: () =>
          subjectScope(prefs, scopeBank) == initialScope &&
          (bank != null || prefs.getString('activeBankId') == active),
      automatic: !manual,
      owner: prefs.getString('user_id'),
      loggedIn: prefs.getBool('loggedin'),
    );
    try {
      return await task.run(
        () => _runLogged(
          bank: bank,
          manual: manual,
          maxChapters: maxChapters,
          deferInstallIfMore: deferInstallIfMore,
          onProgress: onProgress,
        ),
      );
    } on SyncCancelled {
      return const YkbBankSmartSyncResult(error: '同步已暂停', permanentStop: true);
    }
  }

  Future<YkbBankSmartSyncResult> _runLogged({
    QuestionBank? bank,
    required bool manual,
    int? maxChapters,
    required bool deferInstallIfMore,
    void Function(BankProgress)? onProgress,
  }) async {
    _recordDebug(
      '${manual ? '手动' : '自动'}开始${bank == null ? '' : ' · ${bank.name}'}',
    );
    final result = await _run(
      bank: bank,
      manual: manual,
      maxChapters: maxChapters,
      deferInstallIfMore: deferInstallIfMore,
      onProgress: (value) {
        final stage = value.stage.startsWith('同步失败：') ? '同步失败' : value.stage;
        _recordDebug(
          [
            stage,
            if (value.chapter.isNotEmpty) value.chapter,
            if (value.total > 0) '章节 ${value.completed}/${value.total}',
            if (value.expectedQuestions > 0)
              '题目 ${value.questions}/${value.expectedQuestions}',
          ].join(' · '),
        );
        onProgress?.call(value);
      },
    );
    _recordDebug(
      '${result.isSuccess ? '检查完成' : '本批暂停'} · '
      '新增 ${result.addedQuestions} 题 · 更新 ${result.updatedQuestions} 题 · '
      '无权限 ${result.restrictedChapters} 章 · 剩余 ${result.remainingChapters} 章 · '
      '请求 ${result.requestsUsed} 次 · ${result.elapsedMs} ms',
    );
    return result;
  }

  void _recordDebug(String message) =>
      unawaited(SyncDebugLog.instance.record('智能同步 · $message'));

  Future<YkbBankSmartSyncResult> _run({
    QuestionBank? bank,
    bool manual = false,
    int? maxChapters,
    bool deferInstallIfMore = false,
    void Function(BankProgress)? onProgress,
  }) async {
    if (_running) {
      return const YkbBankSmartSyncResult(error: '正在同步中');
    }
    _running = true;
    _requestsUsed = 0;
    final sw = Stopwatch()..start();
    BankSyncStaging? staging;
    String? stateBankId;

    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('loggedin') ?? false)) {
        return const YkbBankSmartSyncResult(
          error: '未登录医考帮',
          permanentStop: true,
        );
      }
      if (!manual && !await isEnabled()) {
        return const YkbBankSmartSyncResult(
          error: '智能同步已关闭',
          permanentStop: true,
        );
      }

      final resolvedBank = bank ?? await _activeBank();
      if (resolvedBank == null || !resolvedBank.isInstalled) {
        return const YkbBankSmartSyncResult(
          error: '当前题库未安装',
          permanentStop: true,
        );
      }
      final subjectId = subjectScope(prefs, resolvedBank.bankId);
      final completeTreeBank = await _usesCompleteTree(resolvedBank);
      if (subjectId != null && completeTreeBank) {
        return const YkbBankSmartSyncResult(
          error: '当前题库来源只支持整库同步，请调整同步范围',
          permanentStop: true,
        );
      }
      final scopeKey = subjectId == null
          ? null
          : jsonEncode({'subject_id': subjectId});
      final userDb = await UserDBHelper().database;
      await _ensureBankState(userDb, resolvedBank.bankId);
      var bankState = await _loadBankState(userDb, resolvedBank.bankId);
      // 队列和退避只适用于生成时的范围，已落库的章节状态可继续使用。
      if (bankState['manifest_json'] != scopeKey) {
        final reset = <String, dynamic>{
          'manifest_json': scopeKey,
          'manifest_hash': '',
          'manifest_fetched_at': 0,
          'manifest_cursor': 0,
          'manifest_partial_json': null,
          'manifest_cursor_identity': null,
          'pending_json': null,
          'next_retry_at': 0,
          'failure_count': 0,
          'last_error': null,
        };
        await _saveBankState(userDb, resolvedBank.bankId, reset);
        bankState = {...bankState, ...reset};
      }
      stateBankId = resolvedBank.bankId;
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      if (!manual) {
        final nextRetry = (bankState['next_retry_at'] as num?)?.toInt() ?? 0;
        if (nextRetry > nowMs) {
          return YkbBankSmartSyncResult(
            error: '退避中，${((nextRetry - nowMs) / 60000).ceil()} 分钟后重试',
            elapsedMs: sw.elapsedMilliseconds,
            retryAfterMs: nextRetry - nowMs,
          );
        }
      }
      if (completeTreeBank) {
        final creation = BankCreationService();
        final nodes = await creation.identities();
        final root = BankIdentityNode.find(nodes, resolvedBank.identityId);
        if (root == null) throw StateError('远端身份不存在');
        final refresh = manual
            ? null
            : await BankRefreshWindow.open(
                bankId: resolvedBank.bankId,
                scope: jsonEncode([
                  prefs.getString('user_id'),
                  resolvedBank.contentHash,
                  resolvedBank.version,
                  root.refreshIdentity,
                ]),
                chapterLimit: max(1, maxChapters ?? _defaultMaxChapters),
                requestLimit: _maxRequestsPerRun,
              );
        final directory =
            refresh?.directory ??
            await Directory.systemTemp.createTemp('bank-refresh-');
        var preserve = false;
        var built = false;
        try {
          final file = await creation.build(
            root: root,
            bankId: resolvedBank.bankId,
            name: resolvedBank.name,
            version: QuestionBankFileService.nextVersion(resolvedBank.version),
            directory: directory,
            refresh: refresh,
            onProgress: onProgress,
            pacing: SyncPacing(
              jitterEnabled: prefs.getBool('sync_ykb_jitter_enabled') ?? false,
              pacingEnabled: prefs.getBool('sync_ykb_pacing_enabled') ?? false,
            ),
          );
          built = true;
          await SyncCancellation.checkpoint();
          Future<void> markChecked() =>
              _saveBankState(userDb, resolvedBank.bankId, {
                'last_sync_at': nowMs,
                'last_success_at': nowMs,
                'failure_count': 0,
                'next_retry_at':
                    nowMs + const Duration(hours: 6).inMilliseconds,
                'last_error': null,
              });
          final changed = await QuestionBankFileService.hasChanges(
            resolvedBank.localPath,
            file.path,
          );
          await SyncCancellation.checkpoint();
          if (!changed) {
            await markChecked();
            onProgress?.call(
              const BankProgress(stage: '题库内容已是最新', finished: true),
            );
            return YkbBankSmartSyncResult(
              requestsUsed: refresh?.requests ?? 0,
              processedChapters: refresh?.completed ?? 0,
              elapsedMs: sw.elapsedMilliseconds,
            );
          }
          final added = await _addedBetween(resolvedBank.localPath, file.path);
          await SyncCancellation.checkpoint();
          onProgress?.call(const BankProgress(stage: '比较与合并题库'));
          await QuestionBankRepository().importFile(
            file.path,
            onConflict: (_) async => BankImportMode.merge,
          );
          await markChecked();
          onProgress?.call(const BankProgress(stage: '同步完成', finished: true));
          return YkbBankSmartSyncResult(
            installed: true,
            requestsUsed: refresh?.requests ?? 0,
            processedChapters: refresh?.completed ?? 0,
            elapsedMs: sw.elapsedMilliseconds,
            addedQuestions: added,
          );
        } on BankRefreshPaused catch (pause) {
          preserve = true;
          return YkbBankSmartSyncResult(
            directoryPending: pause.remaining == 0,
            remainingChapters: pause.remaining,
            processedChapters: refresh!.completed,
            requestsUsed: refresh.requests,
            elapsedMs: sw.elapsedMilliseconds,
          );
        } on SyncCancelled {
          preserve = refresh != null && !built;
          rethrow;
        } finally {
          if (!preserve && await directory.exists()) {
            await directory.delete(recursive: true);
          }
        }
      }

      staging = BankSyncStaging(
        resolvedBank,
        jsonEncode({'owner': prefs.getString('user_id'), 'subject': subjectId}),
      );
      await staging.recover();
      if (staging.legacy) {
        // 2.2.6 曾把暂存章节标成已安装；保留映射但强制重新核验，恢复完整队列。
        await userDb.update(
          'YkbBankChapterState',
          {'remote_count': -1, 'remote_hash': ''},
          where: 'bank_id=?',
          whereArgs: [resolvedBank.bankId],
        );
        await staging.discard();
        final legacyReset = <String, dynamic>{
          'pending_json': null,
          'manifest_cursor': 0,
          'manifest_partial_json': null,
          'manifest_cursor_identity': null,
        };
        await _saveBankState(userDb, resolvedBank.bankId, legacyReset);
        bankState = {...bankState, ...legacyReset};
      }
      final chapterStates = await _loadChapterStates(
        userDb,
        resolvedBank.bankId,
      );
      // 203 描述的是当前账号权限。换号后不能沿用上个账号的冷却状态。
      final restrictedHash =
          'restricted:${_sha256(prefs.getString('user_id') ?? '')}';
      for (final state in chapterStates.values) {
        if (state['match_method'] == 'restricted' &&
            state['remote_hash'] != restrictedHash) {
          state['last_synced_at'] = 0;
        }
      }
      final bankDb = await QuestionBankDatabaseManager().openBank(
        resolvedBank.bankId,
      );
      final localChapters = await _loadLocalChapters(
        bankDb,
        resolvedBank.identityId,
      );
      final localSubjects = await _loadLocalSubjects(bankDb);
      final scope = localSubjects[subjectId];
      if (subjectId != null && scope == null) {
        return const YkbBankSmartSyncResult(error: '所选科目已不存在，请重新选择同步范围');
      }
      onProgress?.call(const BankProgress(stage: '检查远端章节目录'));
      var bankGeneratedAt = 0;
      try {
        bankGeneratedAt =
            Sqflite.firstIntValue(
              await bankDb.rawQuery(
                'SELECT generated_at FROM BankMeta LIMIT 1',
              ),
            ) ??
            0;
      } catch (_) {}

      // 1) 目录：有未完成队列且缓存不旧时直接续传，避免每批都拉 5 次目录。
      final pendingRaw = bankState['pending_json'] as String?;
      final pendingAt =
          (bankState['manifest_fetched_at'] as num?)?.toInt() ?? 0;
      final pending = _pendingForRun(
        pendingRaw,
        pendingAt,
        nowMs,
        scope: scope,
      ).toList();

      _Manifest? manifest;
      if (pending.isEmpty) {
        final savedCursor =
            (bankState['manifest_cursor'] as num?)?.toInt() ?? 0;
        final (identityListHash, lastIdentityId) = _decodeCursorIdentity(
          bankState['manifest_cursor_identity'] as String? ?? '',
        );
        final savedPartial = _decodePartialLeaves(
          bankState['manifest_partial_json'] as String?,
        );
        manifest = await _fetchManifest(
          resolvedBank,
          prefs,
          localChapters,
          chapterStates,
          bankGeneratedAt: bankGeneratedAt,
          scope: scope,
          stateDb: userDb,
          startIdentityIndex: savedCursor,
          lastIdentityId: lastIdentityId,
          identityListHash: identityListHash,
          partialLeaves: savedPartial,
        );
        debugPrint(
          '[ykb-smart-sync] ${resolvedBank.bankId} '
          'manifest=${manifest.leaves.length} chapters, '
          'queue=${manifest.pending.length}, bootstrap=${manifest.bootstraps.length}',
        );
        if (!manifest.complete) {
          final result = YkbBankSmartSyncResult(
            directoryPending: true,
            requestsUsed: _requestsUsed,
            elapsedMs: sw.elapsedMilliseconds,
          );
          await _saveBankState(userDb, resolvedBank.bankId, {
            'last_sync_at': nowMs,
            'next_retry_at': 0,
            'failure_count': 0,
            'last_error': null,
          });
          onProgress?.call(BankProgress(stage: result.summary, finished: true));
          _recordDebug('${result.summary} · 请求 $_requestsUsed 次');
          return result;
        }
        pending.addAll(manifest.pending);
        _recordDebug(
          '目录 ${manifest.leaves.length} 章 · 待同步 ${pending.length} 章',
        );
      }

      final manifestState = <String, Object?>{
        if (manifest != null) ...{
          'manifest_hash': manifest.hash,
          'manifest_fetched_at': nowMs,
          'manifest_cursor': 0,
          'manifest_partial_json': null,
          'manifest_cursor_identity': null,
        },
      };
      // 兼容旧队列，未过期且版本未变的 203 不再占用续传预算。
      if (manifest == null) {
        pending.removeWhere((chapter) {
          final saved = chapterStates[chapter.id];
          return saved != null &&
              saved['match_method'] == 'restricted' &&
              saved['remote_count'] == chapter.count &&
              saved['remote_updated_at'] == chapter.updatedAt &&
              nowMs - ((saved['last_synced_at'] as num?)?.toInt() ?? 0) <
                  _restrictedRetryMs;
        });
      }
      final allPending = List<_RemoteChapter>.from(pending);
      await _saveBankState(userDb, resolvedBank.bankId, {
        ...manifestState,
        'pending_json': await _encodePendingAsync(allPending),
      });
      // 日志只跳过本轮目录中版本未变化的章节，远端再次更新时仍需拉取。
      pending.removeWhere((chapter) {
        final state = staging!.states[chapter.id];
        return state != null &&
            state['remote_count'] == chapter.count &&
            state['remote_updated_at'] == chapter.updatedAt;
      });
      final limit = maxChapters ?? (manual ? 12 : _defaultMaxChapters);
      final batch = pending.take(limit).toList();
      final remaining = pending.skip(limit).toList();
      final chapterStateUpdates = <Map<String, dynamic>>[];
      chapterStateUpdates.addAll(manifest?.bootstraps ?? const []);
      // 2) 逐章拉取 + 映射 + 哈希比对。
      final fetched = <_FetchedChapter>[];
      final stateOnly = <Map<String, dynamic>>[];
      final restrictedStates = <Map<String, dynamic>>[];
      final failed = <_RemoteChapter>[];
      var restricted = 0;
      var completed = 0;
      var fetchedQuestions = 0;
      final expectedQuestions = batch.fold<int>(0, (sum, c) => sum + c.count);

      for (final rc in batch) {
        await SyncCancellation.checkpoint();
        onProgress?.call(
          BankProgress(
            stage: '拉取并比较章节',
            chapter: rc.title,
            completed: completed++,
            total: batch.length,
            questions: fetchedQuestions,
            expectedQuestions: expectedQuestions,
          ),
        );
        if (_requestsUsed >= _maxRequestsPerRun) {
          remaining.insert(0, rc);
          continue;
        }
        await _jitter();
        final fetchResult =
            await YkbBankSyncService.fetchChapterQuestionsResult(
              identityId: rc.identityId,
              appId: rc.appId,
              moduleType: rc.moduleType,
              chapterId: rc.id,
            );
        _requestsUsed++;
        await SyncCancellation.checkpoint();
        if (fetchResult.isRestricted) {
          _recordDebug('${rc.title} · 无权限（203）');
          // 203：当前账号无该章节查看权限。按周重试，避免每轮都撞 203。
          restricted++;
          restrictedStates.add(
            _chapterStateRow(
              resolvedBank.bankId,
              rc,
              restrictedHash,
              '',
              '',
              rc.title,
              'restricted',
              0,
              nowMs,
            ),
          );
          continue;
        }
        if (!fetchResult.isOk || fetchResult.questions == null) {
          final code = fetchResult.code;
          final status = RegExp(r'^\d{1,5}$').hasMatch(code) ? '（$code）' : '';
          _recordDebug('${rc.title} · 拉取失败$status，待重试');
          debugPrint(
            '[ykb-smart-sync] 章节 ${rc.id} 拉取失败: '
            '${fetchResult.code} ${fetchResult.message}',
          );
          failed.add(rc);
          continue;
        }
        final questions = fetchResult.questions!;
        fetchedQuestions += questions.length;
        if (questions.length != rc.count) {
          _recordDebug(
            '${rc.title} · 题量不符（${questions.length}/${rc.count}），待重试',
          );
          // count 与列表不一致：宁可留到下一轮，不把半章数据写进题库。
          debugPrint(
            '[ykb-smart-sync] 章节 ${rc.id} 数量不一致: '
            'list=${questions.length}, manifest=${rc.count}',
          );
          failed.add(rc);
          continue;
        }
        final remoteHash = await _chapterHashAsync(
          questions,
          rc,
          resolvedBank.identityId,
        );
        final oldState = chapterStates[rc.id];
        if (oldState != null &&
            (scope == null || oldState['local_subject_id'] == scope.id) &&
            (oldState['remote_hash']?.toString() ?? '') == remoteHash) {
          stateOnly.add(
            _chapterStateRow(
              resolvedBank.bankId,
              rc,
              remoteHash,
              oldState['local_chapter_id']?.toString() ?? '',
              oldState['local_subject_id']?.toString() ?? '',
              oldState['local_title']?.toString() ?? '',
              oldState['match_method']?.toString() ?? 'hash',
              (oldState['extra_count'] as num?)?.toInt() ?? 0,
              nowMs,
            ),
          );
          continue;
        }

        final mapping = await _resolveMapping(
          rc,
          questions,
          oldState,
          localChapters,
          localSubjects,
          bankDb,
          resolvedBank.identityId,
          scope: scope,
        );
        fetched.add(
          _FetchedChapter(
            rc: rc,
            questions: questions,
            remoteHash: remoteHash,
            mapping: mapping,
          ),
        );
      }

      await SyncCancellation.checkpoint();
      final livePath = await _bankPath(resolvedBank);
      var apply = const _ApplyResult(added: 0, updated: 0, extra: 0);
      final baseVersion =
          RegExp(
            r'^\d+\.\d+\.\d+',
          ).firstMatch(resolvedBank.version)?.group(0) ??
          '3.0.0';
      final deltaVersion = '$baseVersion+delta.${nowMs ~/ 1000}';
      if (fetched.isNotEmpty) {
        await staging.createIfNeeded(livePath);
        onProgress?.call(const BankProgress(stage: '写入暂存题库'));
        apply = await _applyToStaging(
          stagingPath: staging.path,
          bankId: resolvedBank.bankId,
          bankIdentityId: resolvedBank.identityId,
          items: fetched,
          nowMs: nowMs,
          version: deltaVersion,
        );
        await staging.recover();
      }
      chapterStateUpdates.addAll(stateOnly);
      chapterStateUpdates.addAll(restrictedStates);
      final rest = [...failed, ...remaining];
      final values = <String, dynamic>{
        ...manifestState,
        'pending_json': await _encodePendingAsync(rest),
        'last_sync_at': nowMs,
        'last_success_at': nowMs,
        'next_retry_at': failed.isEmpty ? 0 : nowMs + _backoffMs(1),
        'failure_count': failed.isEmpty ? 0 : 1,
        'last_error': failed.isEmpty ? null : '${failed.length} 个章节待重试',
      };
      final defer = deferInstallIfMore && !manual && rest.isNotEmpty;
      var installed = false;
      if (staging.states.isNotEmpty && !defer) {
        await SyncCancellation.checkpoint();
        // 跨批次累计章节日志，安装事务同时发布内容状态和剩余队列。
        onProgress?.call(const BankProgress(stage: '校验与安装'));
        await staging.prepareVersion(deltaVersion, nowMs);
        final journal = staging;
        await QuestionBankRepository().importFile(
          staging.path,
          fromSyncStaging: true,
          expectedBankId: resolvedBank.bankId,
          versionOverride: deltaVersion,
          updateEnabled: false,
          affectedChapterIds: staging.affectedChapters,
          expectedBaseHash: resolvedBank.contentHash,
          onInstalled: (tx, bank) async {
            await _mergeCutRows(tx, journal.cuts, nowMs);
            await _upsertChapterStates(tx, [
              ...journal.states.values,
              ...chapterStateUpdates,
            ]);
            await _saveBankState(tx, resolvedBank.bankId, {
              ...values,
              'last_bank_hash': bank.contentHash,
              'installed_at': nowMs,
            });
          },
        );
        installed = true;
        await staging.discard();
      } else {
        // 正式安装前保留所有需要重放的内容章。无权限和仅核对状态的章
        // 已在用户库提交，无需依赖暂存文件，不能再次排到未处理章节之前。
        if (staging.states.isNotEmpty) {
          final completed = {
            for (final row in [...restrictedStates, ...stateOnly])
              row['remote_chapter_id'],
          };
          values['pending_json'] = await _encodePendingAsync(
            allPending.where((rc) => !completed.contains(rc.id)).toList(),
          );
        }
        await userDb.transaction((tx) async {
          await _upsertChapterStates(tx, chapterStateUpdates);
          await _saveBankState(tx, resolvedBank.bankId, values);
        });
      }
      onProgress?.call(
        BankProgress(
          stage: installed ? '同步完成' : '本批已保存，可继续同步',
          completed: batch.length,
          total: batch.length,
          finished: true,
        ),
      );
      return YkbBankSmartSyncResult(
        installed: installed,
        manifestChapters: manifest?.leaves.length ?? 0,
        queuedChapters: allPending.length,
        processedChapters: fetched.length + stateOnly.length + restricted,
        fetchedChapters: fetched.length,
        restrictedChapters: restricted,
        addedQuestions: apply.added,
        updatedQuestions: apply.updated,
        extraLocalQuestions: apply.extra,
        remainingChapters: rest.length,
        requestsUsed: _requestsUsed,
        elapsedMs: sw.elapsedMilliseconds,
        error: failed.isEmpty ? null : '${failed.length} 个章节待重试',
        retryAfterMs: failed.isEmpty ? null : _backoffMs(1),
      );
    } on SyncCancelled {
      rethrow;
    } catch (e, stack) {
      onProgress?.call(BankProgress(stage: '同步失败：$e'));
      debugPrint('[ykb-smart-sync] 失败: $e');
      debugPrint('$stack');
      // 任意后续批次失败都保留此前已提交的暂存事务与章节日志。
      int? backoffMs;
      try {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getBool('loggedin') ?? false) {
          final bankId = stateBankId;
          if (bankId != null && bankId.isNotEmpty) {
            final userDb = await UserDBHelper().database;
            await _ensureBankState(userDb, bankId);
            final state = await _loadBankState(userDb, bankId);
            final failures =
                ((state['failure_count'] as num?)?.toInt() ?? 0) + 1;
            backoffMs = _backoffMs(failures);
            await _saveBankState(userDb, bankId, {
              'failure_count': failures,
              'next_retry_at':
                  DateTime.now().millisecondsSinceEpoch + backoffMs,
              'last_error': e.toString(),
              'last_sync_at': DateTime.now().millisecondsSinceEpoch,
            });
          }
        }
      } catch (_) {}
      return YkbBankSmartSyncResult(
        error: e.toString(),
        requestsUsed: _requestsUsed,
        elapsedMs: sw.elapsedMilliseconds,
        retryAfterMs: backoffMs,
      );
    } finally {
      _running = false;
    }
  }

  // ---------------------------------------------------------------------------
  // 目录 / 选择
  // ---------------------------------------------------------------------------

  Future<QuestionBank?> _activeBank() async {
    final repository = QuestionBankRepository();
    return repository.find(await repository.activeBankId());
  }

  Future<int> _addedBetween(String localPath, String incomingPath) async {
    final db = await openDatabase(
      localPath,
      readOnly: true,
      singleInstance: false,
    );
    try {
      await db.execute('ATTACH DATABASE ? AS incoming', [incomingPath]);
      return Sqflite.firstIntValue(
            await db.rawQuery(
              'SELECT COUNT(*) FROM incoming.Question r WHERE NOT EXISTS (SELECT 1 FROM Question l WHERE l.id = r.id)',
            ),
          ) ??
          0;
    } finally {
      await db.close();
    }
  }

  Future<_Manifest> _fetchManifest(
    QuestionBank bank,
    SharedPreferences prefs,
    Map<String, _LocalChapter> localChapters,
    Map<String, Map<String, dynamic>> chapterStates, {
    required int bankGeneratedAt,
    _LocalSubject? scope,
    required Database stateDb,
    int startIdentityIndex = 0,
    String lastIdentityId = '',
    String identityListHash = '',
    List<_RemoteChapter>? partialLeaves,
  }) async {
    await _jitter();
    final identityResp = await basicReq('/allQuestion/question/subjectV2', {
      'user_id': prefs.getString('user_id') ?? '',
    }, method: 'GET');
    _requestsUsed++;
    await SyncCancellation.checkpoint();
    if (identityResp['code']?.toString() != '200') {
      throw StateError('身份目录拉取失败：${identityResp['code']}');
    }
    final tree = _asList(identityResp['data']);
    final identityNode = _findNode(tree, bank.identityId);
    if (identityNode == null) {
      throw StateError('身份树中找不到 ${bank.identityId}');
    }
    final entries = _asList(
      identityNode['children'],
    ).where((e) => (e['identity_id']?.toString() ?? '0') != '0').toList();
    final identityKeys = entries.map(_manifestEntryKey).toList();
    final currentIdentityListHash = _sha256(identityKeys.join('\n'));

    final canResume =
        partialLeaves != null &&
        startIdentityIndex > 0 &&
        startIdentityIndex <= entries.length &&
        identityListHash == currentIdentityListHash &&
        identityKeys[startIdentityIndex - 1] == lastIdentityId;
    final startCursor = canResume ? startIdentityIndex : 0;
    var nextIdentityIndex = startCursor;
    final leaves = <_RemoteChapter>[if (canResume) ...partialLeaves];
    var savedCursor = startCursor;

    Future<void> savePartialCursor() async {
      if (nextIdentityIndex <= savedCursor ||
          nextIdentityIndex >= entries.length) {
        return;
      }
      final encoded = await _encodePendingAsync(leaves);
      await _saveBankState(stateDb, bank.bankId, {
        'manifest_cursor': nextIdentityIndex,
        'manifest_partial_json': encoded,
        'manifest_cursor_identity': _encodeCursorIdentity(
          currentIdentityListHash,
          identityKeys[nextIdentityIndex - 1],
        ),
      });
      savedCursor = nextIdentityIndex;
    }

    try {
      for (var index = nextIdentityIndex; index < entries.length; index++) {
        await SyncCancellation.checkpoint();
        final entry = entries[index];
        if (_requestsUsed >= _maxRequestsPerRun) {
          break;
        }
        await _jitter();
        final chapterResp = await basicReq('/allquestion/question/chapter', {
          'identity_id': entry['identity_id'].toString(),
          'category': 'chapter',
          'type': 'all',
          'module_type': (entry['module_type'] ?? '1').toString(),
          'am_pm': '',
          'search_where': '[]',
          'app_id': (entry['app_id'] ?? '40').toString(),
        });
        _requestsUsed++;
        await SyncCancellation.checkpoint();
        if (chapterResp['code']?.toString() != '200') {
          throw StateError('章节目录拉取失败：${chapterResp['code']}');
        }
        final identityId = entry['identity_id'].toString();
        final appId = (entry['app_id'] ?? '40').toString();
        final moduleType = (entry['module_type'] ?? '1').toString();
        for (final subject in _asList(chapterResp['data'])) {
          final subjectId = (subject['chapter_id'] ?? '').toString();
          final subjectTitle = subject['title']?.toString() ?? '';
          _collectLeaves(
            subject,
            identityId,
            appId,
            moduleType,
            subjectId,
            subjectTitle,
            leaves,
          );
        }
        nextIdentityIndex = index + 1;
        // 避免每步重编码全量章节写库导致 O(N^2) 阻塞；仅周期性或在预算/异常中止时落盘。
        if ((nextIdentityIndex - startCursor) % 8 == 0 &&
            nextIdentityIndex < entries.length) {
          await savePartialCursor();
        }
        await Future<void>.delayed(Duration.zero);
      }
      if (nextIdentityIndex < entries.length) {
        await SyncCancellation.checkpoint();
        await savePartialCursor();
        return const _Manifest(
          leaves: [],
          pending: [],
          bootstraps: [],
          hash: '',
          complete: false,
        );
      }
    } catch (error) {
      if (error is! SyncCancelled) {
        try {
          await savePartialCursor();
        } catch (_) {}
      }
      rethrow;
    }

    // 同一章节可能被多个入口返回，按远端章节 ID 去重。
    final byId = <String, _RemoteChapter>{};
    for (final leaf in scope == null ? leaves : _subjectLeaves(leaves, scope)) {
      byId.putIfAbsent(leaf.id, () => leaf);
    }
    final unique = byId.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    final hash = _sha256(
      unique
          .map((e) => '${e.id}|${e.identityId}|${e.count}|${e.updatedAt}')
          .join('\n'),
    );

    final bootstraps = <Map<String, dynamic>>[];
    final pending = <_RemoteChapter>[];
    final lastChapterId = prefs.getString('lastChapterId') ?? '';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final leaf in unique) {
      final state = chapterStates[leaf.id];
      if (state != null &&
          (state['remote_count'] as num?)?.toInt() == leaf.count &&
          (state['remote_updated_at']?.toString() ?? '') == leaf.updatedAt &&
          (scope == null ||
              state['local_subject_id'] == scope.id ||
              state['match_method'] == 'restricted')) {
        final method = state['match_method']?.toString() ?? '';
        final lastSynced = (state['last_synced_at'] as num?)?.toInt() ?? 0;
        // 无权限章节按周重试；期间不占用请求预算。
        if (method != 'restricted' || nowMs - lastSynced < _restrictedRetryMs) {
          continue;
        }
        pending.add(leaf);
        continue;
      }
      if (state == null) {
        final sameId = localChapters[leaf.id];
        if (sameId != null && sameId.norm == leaf.norm) {
          if (scope == null &&
              !bank.version.contains('+delta.') &&
              sameId.total == leaf.count &&
              !_updatedAfterBank(leaf.updatedAt, bankGeneratedAt)) {
            bootstraps.add(
              _chapterStateRow(
                bank.bankId,
                leaf,
                '',
                sameId.id,
                sameId.subjectId,
                sameId.name,
                'id-title-count',
                0,
                nowMs,
              ),
            );
          } else {
            // 题量变化或远端章节在题库生成后更新过：必须拉取校验，
            // 不能按标题/题量猜测，避免映射到别的章节。
            pending.add(leaf);
          }
          continue;
        }
      }
      pending.add(leaf);
    }

    pending.sort((a, b) {
      final ap = _priority(a, lastChapterId, localChapters);
      final bp = _priority(b, lastChapterId, localChapters);
      if (ap != bp) return ap.compareTo(bp);
      final at = a.updatedAt.compareTo(b.updatedAt);
      if (at != 0) return -at;
      return a.id.compareTo(b.id);
    });

    return _Manifest(
      leaves: unique,
      pending: pending,
      bootstraps: bootstraps,
      hash: hash,
    );
  }

  Iterable<_RemoteChapter> _subjectLeaves(
    Iterable<_RemoteChapter> leaves,
    _LocalSubject scope,
  ) {
    final name = _normTitle(scope.name);
    final matches = leaves.where(
      (chapter) =>
          chapter.subjectId.isNotEmpty &&
          name.isNotEmpty &&
          _normTitle(chapter.subjectTitle) == name,
    );
    final subjectIds = matches.map((chapter) => chapter.subjectId).toSet();
    if (subjectIds.contains(scope.id)) {
      return matches.where((chapter) => chapter.subjectId == scope.id);
    }
    if (subjectIds.length == 1) return matches;
    throw StateError(
      subjectIds.isEmpty
          ? '远端目录中找不到科目「${scope.name}」'
          : '远端存在多个同名科目「${scope.name}」',
    );
  }

  int _priority(
    _RemoteChapter rc,
    String lastChapterId,
    Map<String, _LocalChapter> localChapters,
  ) {
    if (rc.id == lastChapterId) return 0;
    final local = localChapters[rc.id];
    if (local != null && local.norm == rc.norm) return 1;
    if (localChapters.values.any((c) => c.norm == rc.norm)) return 2;
    return 3;
  }

  void _collectLeaves(
    Map<String, dynamic> node,
    String identityId,
    String appId,
    String moduleType,
    String subjectId,
    String subjectTitle,
    List<_RemoteChapter> out,
  ) {
    final children = _asList(node['children']);
    final id = (node['chapter_id'] ?? node['id'] ?? '').toString();
    final title = node['title']?.toString() ?? '';
    if (children.isEmpty) {
      if (id.isEmpty) return;
      out.add(
        _RemoteChapter(
          id: id,
          identityId: identityId,
          subjectId: subjectId,
          subjectTitle: subjectTitle,
          title: title,
          count: int.tryParse(node['count']?.toString() ?? '') ?? 0,
          updatedAt: node['updated_at']?.toString() ?? '',
          appId: appId,
          moduleType: moduleType,
        ),
      );
      return;
    }
    for (final child in children) {
      _collectLeaves(
        child,
        identityId,
        appId,
        moduleType,
        subjectId,
        subjectTitle,
        out,
      );
    }
  }

  Map<String, dynamic>? _findNode(
    List<Map<String, dynamic>> nodes,
    String identityId,
  ) {
    for (final node in nodes) {
      if (node['identity_id']?.toString() == identityId) return node;
      final found = _findNode(_asList(node['children']), identityId);
      if (found != null) return found;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 章节映射
  // ---------------------------------------------------------------------------

  Future<_ChapterMapping> _resolveMapping(
    _RemoteChapter rc,
    List<Map<String, dynamic>> questions,
    Map<String, dynamic>? oldState,
    Map<String, _LocalChapter> localChapters,
    Map<String, _LocalSubject> localSubjects,
    Database bankDb,
    String bankIdentityId, {
    _LocalSubject? scope,
  }) async {
    final candidates = scope == null
        ? localChapters
        : {
            for (final chapter in localChapters.values)
              if (chapter.subjectId == scope.id) chapter.id: chapter,
          };
    final oldLocalId = oldState?['local_chapter_id']?.toString() ?? '';
    if (oldLocalId.isNotEmpty && candidates.containsKey(oldLocalId)) {
      final local = candidates[oldLocalId]!;
      return _ChapterMapping(
        localChapterId: local.id,
        localSubjectId: local.subjectId,
        localTitle: local.name,
        method: 'state',
        confidence: 1,
        isNewChapter: false,
        isNewSubject: false,
        subjectName: '',
      );
    }

    final same = candidates[rc.id];
    if (same != null && same.norm == rc.norm) {
      return _ChapterMapping(
        localChapterId: same.id,
        localSubjectId: same.subjectId,
        localTitle: same.name,
        method: 'id-title',
        confidence: 1,
        isNewChapter: false,
        isNewSubject: false,
        subjectName: '',
      );
    }

    final exact = candidates.values.where((c) => c.norm == rc.norm).toList();
    if (exact.length == 1) {
      final c = exact.first;
      return _ChapterMapping(
        localChapterId: c.id,
        localSubjectId: c.subjectId,
        localTitle: c.name,
        method: 'title',
        confidence: 0.95,
        isNewChapter: false,
        isNewSubject: false,
        subjectName: '',
      );
    }
    if (exact.length > 1) {
      final sameSubject = exact
          .where((c) => c.subjectId == rc.subjectId)
          .toList();
      if (sameSubject.length == 1) {
        final c = sameSubject.first;
        return _ChapterMapping(
          localChapterId: c.id,
          localSubjectId: c.subjectId,
          localTitle: c.name,
          method: 'title-subject',
          confidence: 0.94,
          isNewChapter: false,
          isNewSubject: false,
          subjectName: '',
        );
      }
    }

    _LocalChapter? best;
    var bestScore = 0.0;
    for (final c in candidates.values) {
      if (c.norm.isEmpty) continue;
      final score =
          _similarity(rc.norm, c.norm) +
          (c.subjectId == rc.subjectId ? 0.03 : 0);
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    if (best != null && bestScore >= 0.86) {
      return _ChapterMapping(
        localChapterId: best.id,
        localSubjectId: best.subjectId,
        localTitle: best.name,
        method: 'fuzzy',
        confidence: bestScore,
        isNewChapter: false,
        isNewSubject: false,
        subjectName: '',
      );
    }

    final overlap = await _matchByOverlap(
      rc,
      questions,
      candidates,
      bankDb,
      bankIdentityId,
    );
    if (overlap != null) return overlap;

    return _newChapterMapping(rc, localChapters, localSubjects, scope: scope);
  }

  Future<_ChapterMapping?> _matchByOverlap(
    _RemoteChapter rc,
    List<Map<String, dynamic>> questions,
    Map<String, _LocalChapter> localChapters,
    Database bankDb,
    String bankIdentityId,
  ) async {
    final ids = questions
        .map((q) => q['id']?.toString() ?? '')
        .where((e) => e.isNotEmpty)
        .toList();
    if (ids.isEmpty) return null;

    final existing = <String>[];
    for (var i = 0; i < ids.length; i += 400) {
      final slice = ids.sublist(i, min(i + 400, ids.length));
      final ph = List.filled(slice.length, '?').join(',');
      final rows = await bankDb.rawQuery(
        'SELECT id FROM Question WHERE id IN ($ph)',
        slice,
      );
      existing.addAll(rows.map((r) => r['id']?.toString() ?? ''));
    }
    if (existing.isEmpty) return null;

    final counts = <String, int>{};
    for (var i = 0; i < existing.length; i += 400) {
      final slice = existing.sublist(i, min(i + 400, existing.length));
      final ph = List.filled(slice.length, '?').join(',');
      final rows = await bankDb.rawQuery(
        'SELECT chapter_id, COUNT(*) c FROM IdentityQuestion '
        'WHERE identity_id = ? AND question_id IN ($ph) '
        'GROUP BY chapter_id',
        [bankIdentityId, ...slice],
      );
      for (final row in rows) {
        final cid = row['chapter_id']?.toString() ?? '';
        if (cid.isEmpty) continue;
        counts[cid] = (counts[cid] ?? 0) + ((row['c'] as num?)?.toInt() ?? 0);
      }
    }
    if (counts.isEmpty) return null;

    String? bestId;
    var bestOverlap = 0;
    var bestRatio = 0.0;
    for (final entry in counts.entries) {
      final local = localChapters[entry.key];
      if (local == null) continue;
      final denom = min(local.total, rc.count);
      final ratio = denom > 0 ? entry.value / denom : 0.0;
      if (entry.value > bestOverlap ||
          (entry.value == bestOverlap && ratio > bestRatio)) {
        bestId = entry.key;
        bestOverlap = entry.value;
        bestRatio = ratio;
      }
    }
    if (bestId == null || bestOverlap < 5 || bestRatio < 0.30) return null;
    final local = localChapters[bestId]!;
    return _ChapterMapping(
      localChapterId: local.id,
      localSubjectId: local.subjectId,
      localTitle: local.name,
      method: 'overlap',
      confidence: bestRatio,
      isNewChapter: false,
      isNewSubject: false,
      subjectName: '',
    );
  }

  _ChapterMapping _newChapterMapping(
    _RemoteChapter rc,
    Map<String, _LocalChapter> localChapters,
    Map<String, _LocalSubject> localSubjects, {
    _LocalSubject? scope,
  }) {
    final collisionName = scope == null ? rc.title : '${scope.id}|${rc.title}';
    final localChapterId = localChapters.containsKey(rc.id)
        ? 'ykb_${rc.id}_${_hash8(collisionName)}'
        : rc.id;
    if (scope != null) {
      return _ChapterMapping(
        localChapterId: localChapterId,
        localSubjectId: scope.id,
        localTitle: rc.title,
        method: 'new',
        confidence: 0,
        isNewChapter: true,
        isNewSubject: false,
        subjectName: scope.name,
      );
    }
    var subjectId = rc.subjectId;
    var subjectName = rc.subjectTitle;
    var isNewSubject = true;
    final byId = localSubjects[rc.subjectId];
    if (byId != null &&
        (_normTitle(byId.name) == _normTitle(rc.subjectTitle) ||
            byId.name == rc.subjectTitle)) {
      subjectId = byId.id;
      subjectName = byId.name;
      isNewSubject = false;
    } else if (byId != null) {
      subjectId = 'ykb_sub_${rc.subjectId}_${_hash8(rc.title)}';
    } else {
      final byName = localSubjects.values
          .where((s) => _normTitle(s.name) == _normTitle(rc.subjectTitle))
          .toList();
      if (byName.length == 1) {
        subjectId = byName.first.id;
        subjectName = byName.first.name;
        isNewSubject = false;
      } else if (localSubjects.containsKey(subjectId)) {
        subjectId = 'ykb_sub_${rc.subjectId}_${_hash8(rc.title)}';
      }
    }
    return _ChapterMapping(
      localChapterId: localChapterId,
      localSubjectId: subjectId,
      localTitle: rc.title,
      method: 'new',
      confidence: 0,
      isNewChapter: true,
      isNewSubject: isNewSubject,
      subjectName: subjectName,
    );
  }

  // ---------------------------------------------------------------------------
  // staging 应用 + 原子安装
  // ---------------------------------------------------------------------------

  Future<_ApplyResult> _applyToStaging({
    required String stagingPath,
    required String bankId,
    required String bankIdentityId,
    required List<_FetchedChapter> items,
    required int nowMs,
    required String version,
  }) async {
    final db = await openDatabase(stagingPath);
    var added = 0;
    var updated = 0;
    var extra = 0;
    try {
      await db.rawQuery('PRAGMA foreign_keys = ON');
      for (final item in items) {
        final m = item.mapping;
        await SyncCancellation.checkpoint();
        await db.transaction((tx) async {
          if (m.isNewSubject) {
            await tx.insert('Subject', {
              'id': m.localSubjectId,
              'name': m.subjectName,
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
          if (m.isNewChapter) {
            await tx.insert('Chapter', {
              'id': m.localChapterId,
              'name': m.localTitle,
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
          await tx.insert('IdentitySubject', {
            'identity_id': bankIdentityId,
            'subject_id': m.localSubjectId,
            'total': 0,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          await tx.insert('IdentityChapter', {
            'identity_id': bankIdentityId,
            'subject_id': m.localSubjectId,
            'chapter_id': m.localChapterId,
            'total': 0,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          for (var offset = 0; offset < item.questions.length;) {
            await SyncCancellation.checkpoint();
            var end = offset;
            var size = 0;
            while (end < item.questions.length &&
                end - offset < 100 &&
                size < 128 * 1024) {
              size += item.questions[end].toString().length * 2;
              end++;
            }
            final questions = item.questions.sublist(offset, end);
            final chapterId = m.localChapterId;
            final subjectId = m.localSubjectId;
            final rows = await Isolate.run(
              () => questions.map((q) {
                final row = YkbBankSyncService.questionRow(q, bankIdentityId, {
                  'id': chapterId,
                  'parentId': subjectId,
                });
                row['cut_question'] = '0';
                row['user_answer'] = '';
                return row;
              }).toList(),
            );
            final ids = rows.map((row) => row['id'] as String).toList();
            final existing = await tx.query(
              'Question',
              where: 'id IN (${List.filled(ids.length, '?').join(',')})',
              whereArgs: ids,
            );
            final changed = await Isolate.run(() {
              final old = {for (final row in existing) row['id']: row};
              return rows
                  .where(
                    (row) =>
                        old[row['id']] == null ||
                        _rowHashPure(old[row['id']]!) != _rowHashPure(row),
                  )
                  .toList();
            });
            await SyncCancellation.checkpoint();
            {
              final batch = tx.batch();
              final oldIds = existing.map((row) => row['id']).toSet();
              for (final row in changed) {
                if (oldIds.contains(row['id'])) {
                  batch.update(
                    'Question',
                    row,
                    where: 'id=?',
                    whereArgs: [row['id']],
                  );
                  updated++;
                } else {
                  batch.insert(
                    'Question',
                    row,
                    conflictAlgorithm: ConflictAlgorithm.ignore,
                  );
                  added++;
                }
              }
              for (final row in rows) {
                batch.insert('IdentityQuestion', {
                  'identity_id': bankIdentityId,
                  'subject_id': subjectId,
                  'chapter_id': chapterId,
                  'question_id': row['id'],
                }, conflictAlgorithm: ConflictAlgorithm.ignore);
              }
              await batch.apply(noResult: true);
            }
            offset = end;
            await Future<void>.delayed(Duration.zero);
          }
          await SyncCancellation.checkpoint();
          final count =
              Sqflite.firstIntValue(
                await tx.rawQuery(
                  'SELECT COUNT(*) FROM IdentityQuestion WHERE identity_id=? AND chapter_id=?',
                  [bankIdentityId, m.localChapterId],
                ),
              ) ??
              0;
          item.extraCount = max(0, count - item.questions.length);
          extra += item.extraCount;
          await tx.update(
            'IdentityChapter',
            {'total': count},
            where: 'identity_id=? AND subject_id=? AND chapter_id=?',
            whereArgs: [bankIdentityId, m.localSubjectId, m.localChapterId],
          );
          await tx.rawUpdate(
            'UPDATE IdentitySubject SET total=(SELECT COUNT(*) FROM IdentityQuestion '
            'WHERE identity_id=? AND subject_id=?) WHERE identity_id=? AND subject_id=?',
            [
              bankIdentityId,
              m.localSubjectId,
              bankIdentityId,
              m.localSubjectId,
            ],
          );
          await BankSyncStaging.record(
            tx,
            _chapterStateRow(
              bankId,
              item.rc,
              item.remoteHash,
              m.localChapterId,
              m.localSubjectId,
              m.localTitle,
              m.method,
              item.extraCount,
              nowMs,
            ),
            [
              for (final q in item.questions)
                if ((q['id']?.toString() ?? '').isNotEmpty &&
                    (q['cut_question']?.toString() == '1' ||
                        q['cut_question']?.toString() == 'cutted'))
                  {
                    'qid': q['id'].toString(),
                    'chapterId': m.localChapterId,
                    'subjectId': m.localSubjectId,
                  },
            ],
          );
        });
      }
      // 分批可重放写入结束后更新产物统计；完整校验由安装前的独立校验器执行。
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
    return _ApplyResult(added: added, updated: updated, extra: extra);
  }

  /// 仅在正式安装事务内合并斩题状态，保留已有作答与收藏。
  Future<void> _mergeCutRows(
    DatabaseExecutor tx,
    List<Map<String, dynamic>> cuts,
    int nowMs,
  ) async {
    final batch = tx.batch();
    for (final cut in cuts) {
      batch.rawInsert(
        'INSERT OR IGNORE INTO Question '
        '(id, chapter_id, chapter_parent_id, cut_question, status, collection, updated_at) '
        "VALUES (?, ?, ?, '1', 0, 0, ?)",
        [cut['qid'], cut['chapterId'], cut['subjectId'], nowMs],
      );
      batch.rawUpdate(
        "UPDATE Question SET cut_question='1', updated_at=? WHERE id=? "
        "AND COALESCE(cut_question,'0') NOT IN ('1','cutted')",
        [nowMs, cut['qid']],
      );
    }
    await batch.apply(noResult: true);
  }

  Future<String> _bankPath(QuestionBank bank) async {
    if (bank.localPath.isNotEmpty && await File(bank.localPath).exists()) {
      return bank.localPath;
    }
    return QuestionBankDatabaseManager().pathFor(bank.bankId);
  }

  // ---------------------------------------------------------------------------
  // 本地索引 / 状态
  // ---------------------------------------------------------------------------

  Future<Map<String, _LocalChapter>> _loadLocalChapters(
    Database bankDb,
    String bankIdentityId,
  ) async {
    final rows = await bankDb.rawQuery(
      'SELECT c.id AS id, c.name AS name, '
      'ic.subject_id AS subject_id, ic.total AS total '
      'FROM Chapter c LEFT JOIN IdentityChapter ic '
      'ON ic.chapter_id = c.id AND ic.identity_id = ?',
      [bankIdentityId],
    );
    final map = <String, _LocalChapter>{};
    for (final row in rows) {
      final id = row['id']?.toString() ?? '';
      if (id.isEmpty || map.containsKey(id)) continue;
      final name = row['name']?.toString() ?? '';
      map[id] = _LocalChapter(
        id: id,
        name: name,
        subjectId: row['subject_id']?.toString() ?? '',
        total: (row['total'] as num?)?.toInt() ?? 0,
        norm: _normTitle(name),
      );
    }
    return map;
  }

  Future<Map<String, _LocalSubject>> _loadLocalSubjects(Database bankDb) async {
    final rows = await bankDb.query('Subject', columns: ['id', 'name']);
    return {
      for (final row in rows)
        row['id'].toString(): _LocalSubject(
          id: row['id'].toString(),
          name: row['name']?.toString() ?? '',
        ),
    };
  }

  Future<Map<String, dynamic>> _loadBankState(
    Database db,
    String bankId,
  ) async {
    final rows = await db.query(
      'YkbBankSyncState',
      where: 'bank_id = ?',
      whereArgs: [bankId],
      limit: 1,
    );
    return rows.isEmpty
        ? <String, dynamic>{'bank_id': bankId}
        : Map<String, dynamic>.from(rows.first);
  }

  Future<void> _ensureBankState(Database db, String bankId) async {
    await db.insert('YkbBankSyncState', {
      'bank_id': bankId,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> _saveBankState(
    DatabaseExecutor db,
    String bankId,
    Map<String, dynamic> values,
  ) async {
    await db.update(
      'YkbBankSyncState',
      values,
      where: 'bank_id = ?',
      whereArgs: [bankId],
    );
  }

  Future<Map<String, Map<String, dynamic>>> _loadChapterStates(
    Database db,
    String bankId,
  ) async {
    final rows = await db.query(
      'YkbBankChapterState',
      where: 'bank_id = ?',
      whereArgs: [bankId],
    );
    return {
      for (final row in rows)
        row['remote_chapter_id'].toString(): Map<String, dynamic>.from(row),
    };
  }

  Future<void> _upsertChapterStates(
    DatabaseExecutor db,
    List<Map<String, dynamic>> rows,
  ) async {
    if (rows.isEmpty) return;
    Future<void> write(DatabaseExecutor tx) async {
      final batch = tx.batch();
      for (final row in rows) {
        batch.insert(
          'YkbBankChapterState',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.apply(noResult: true);
    }

    if (db is Database) {
      await db.transaction(write);
    } else {
      await write(db);
    }
  }

  Map<String, dynamic> _chapterStateRow(
    String bankId,
    _RemoteChapter rc,
    String remoteHash,
    String localChapterId,
    String localSubjectId,
    String localTitle,
    String method,
    int extraCount,
    int nowMs,
  ) {
    return {
      'bank_id': bankId,
      'remote_chapter_id': rc.id,
      'remote_identity_id': rc.identityId,
      'remote_subject_id': rc.subjectId,
      'remote_title': rc.title,
      'remote_count': rc.count,
      'remote_updated_at': rc.updatedAt,
      'remote_hash': remoteHash,
      'local_chapter_id': localChapterId,
      'local_subject_id': localSubjectId,
      'local_title': localTitle,
      'match_method': method,
      'extra_count': extraCount,
      'last_synced_at': nowMs,
    };
  }

  // ---------------------------------------------------------------------------
  // 工具
  // ---------------------------------------------------------------------------

  Future<void> _jitter() async {
    final ms =
        _minRequestGapMs +
        Random().nextInt(_maxRequestGapMs - _minRequestGapMs + 1);
    final task = SyncCancellation.current;
    if (task != null) {
      await task.delay(Duration(milliseconds: ms));
    } else {
      await Future<void>.delayed(Duration(milliseconds: ms));
    }
  }

  static int _backoffMs(int failures) {
    final minutes = min(24 * 60, 15 * (1 << min(failures, 7)));
    return minutes * 60 * 1000;
  }

  Future<String> _chapterHashAsync(
    List<Map<String, dynamic>> questions,
    _RemoteChapter rc,
    String bankIdentityId,
  ) {
    if (questions.length < 20) {
      return Future.value(
        _computeChapterHashPure(questions, rc.id, rc.subjectId, bankIdentityId),
      );
    }
    final rcId = rc.id;
    final subjectId = rc.subjectId;
    return Isolate.run(
      () => _computeChapterHashPure(questions, rcId, subjectId, bankIdentityId),
    );
  }

  String _rowHash(Map<String, dynamic> row) => _rowHashPure(row);

  String _sha256(String value) => sha256.convert(utf8.encode(value)).toString();

  String _hash8(String value) => _sha256(value).substring(0, 8);

  bool _updatedAfterBank(String updatedAt, int bankGeneratedAtSeconds) {
    if (updatedAt.isEmpty || bankGeneratedAtSeconds <= 0) return false;
    final dt = DateTime.tryParse(updatedAt);
    if (dt == null) return false;
    return dt.millisecondsSinceEpoch > bankGeneratedAtSeconds * 1000;
  }

  String _normTitle(String title) {
    var t = title;
    t = t.replaceAll(RegExp(r'第[一二三四五六七八九十百千万零〇0-9０-９]+[章节部分篇讲]'), '');
    t = t.replaceAll(RegExp(r'[\s\-—_、，,。.：:；;（）()【】\[\]《》<>]'), '');
    return t;
  }

  double _similarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1;
    final lcs = _lcsRatio(a, b);
    return lcs;
  }

  double _lcsRatio(String a, String b) {
    final n = a.length;
    final m = b.length;
    if (n == 0 || m == 0) return 0;
    var prev = List<int>.filled(m + 1, 0);
    for (var i = 1; i <= n; i++) {
      final cur = List<int>.filled(m + 1, 0);
      for (var j = 1; j <= m; j++) {
        cur[j] = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)
            ? prev[j - 1] + 1
            : (prev[j] > cur[j - 1] ? prev[j] : cur[j - 1]);
      }
      prev = cur;
    }
    return 2 * prev[m] / (n + m);
  }

  List<Map<String, dynamic>> _asList(dynamic data) {
    if (data is List) {
      return data
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return const [];
  }

  List<_RemoteChapter> _pendingForRun(
    String? raw,
    int fetchedAt,
    int nowMs, {
    _LocalSubject? scope,
  }) {
    if (raw == null || raw.isEmpty || nowMs - fetchedAt >= _pendingTtlMs) {
      return [];
    }
    final cached = _decodePending(raw);
    if (scope != null &&
        cached.any(
          (chapter) =>
              _normTitle(chapter.subjectTitle) != _normTitle(scope.name),
        )) {
      return [];
    }
    return cached;
  }

  List<_RemoteChapter>? _decodePartialLeaves(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return null;
      return list
          .whereType<Map>()
          .map((e) => _RemoteChapter.fromJson(Map<String, dynamic>.from(e)))
          .where((chapter) => chapter.id.isNotEmpty && chapter.count >= 0)
          .toList();
    } catch (_) {
      return null;
    }
  }

  List<_RemoteChapter> _decodePending(String raw) {
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((e) => _RemoteChapter.fromJson(Map<String, dynamic>.from(e)))
          .where((chapter) => chapter.id.isNotEmpty && chapter.count >= 0)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  String _encodePending(List<_RemoteChapter> list) =>
      jsonEncode(list.map((e) => e.toJson()).toList());

  Future<String> _encodePendingAsync(List<_RemoteChapter> list) {
    if (list.length <= 100) return Future.value(_encodePending(list));
    final maps = [for (final e in list) e.toJson()];
    return Isolate.run(() => jsonEncode(maps));
  }

  String _encodeCursorIdentity(String listHash, String lastIdentityId) =>
      jsonEncode({'list_hash': listHash, 'last_identity_id': lastIdentityId});

  String _manifestEntryKey(Map<String, dynamic> entry) =>
      '${entry['identity_id'] ?? ''}|${entry['app_id'] ?? '40'}|${entry['module_type'] ?? '1'}';

  (String, String) _decodeCursorIdentity(String raw) {
    try {
      final data = jsonDecode(raw);
      if (data is Map) {
        return (
          data['list_hash']?.toString() ?? '',
          data['last_identity_id']?.toString() ?? '',
        );
      }
    } catch (_) {}
    return ('', '');
  }
}

// -----------------------------------------------------------------------------
// 内部数据模型
// -----------------------------------------------------------------------------

class _Manifest {
  final List<_RemoteChapter> leaves;
  final List<_RemoteChapter> pending;
  final List<Map<String, dynamic>> bootstraps;
  final String hash;
  final bool complete;

  const _Manifest({
    required this.leaves,
    required this.pending,
    required this.bootstraps,
    required this.hash,
    this.complete = true,
  });
}

class _RemoteChapter {
  final String id;
  final String identityId;
  final String subjectId;
  final String subjectTitle;
  final String title;
  final int count;
  final String updatedAt;
  final String appId;
  final String moduleType;

  const _RemoteChapter({
    required this.id,
    required this.identityId,
    required this.subjectId,
    required this.subjectTitle,
    required this.title,
    required this.count,
    required this.updatedAt,
    required this.appId,
    required this.moduleType,
  });

  String get norm => _normStatic(title);

  Map<String, dynamic> toJson() => {
    'id': id,
    'identityId': identityId,
    'subjectId': subjectId,
    'subjectTitle': subjectTitle,
    'title': title,
    'count': count,
    'updatedAt': updatedAt,
    'appId': appId,
    'moduleType': moduleType,
  };

  factory _RemoteChapter.fromJson(Map<String, dynamic> json) => _RemoteChapter(
    id: json['id']?.toString() ?? '',
    identityId: json['identityId']?.toString() ?? '',
    subjectId: json['subjectId']?.toString() ?? '',
    subjectTitle: json['subjectTitle']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    count: (json['count'] as num?)?.toInt() ?? 0,
    updatedAt: json['updatedAt']?.toString() ?? '',
    appId: json['appId']?.toString() ?? '40',
    moduleType: json['moduleType']?.toString() ?? '1',
  );
}

class _LocalChapter {
  final String id;
  final String name;
  final String subjectId;
  final int total;
  final String norm;

  const _LocalChapter({
    required this.id,
    required this.name,
    required this.subjectId,
    required this.total,
    required this.norm,
  });
}

class _LocalSubject {
  final String id;
  final String name;

  const _LocalSubject({required this.id, required this.name});
}

class _ChapterMapping {
  final String localChapterId;
  final String localSubjectId;
  final String localTitle;
  final String method;
  final double confidence;
  final bool isNewChapter;
  final bool isNewSubject;
  final String subjectName;

  const _ChapterMapping({
    required this.localChapterId,
    required this.localSubjectId,
    required this.localTitle,
    required this.method,
    required this.confidence,
    required this.isNewChapter,
    required this.isNewSubject,
    required this.subjectName,
  });
}

class _FetchedChapter {
  final _RemoteChapter rc;
  final List<Map<String, dynamic>> questions;
  final String remoteHash;
  final _ChapterMapping mapping;
  int extraCount = 0;

  _FetchedChapter({
    required this.rc,
    required this.questions,
    required this.remoteHash,
    required this.mapping,
  });
}

class _ApplyResult {
  final int added;
  final int updated;
  final int extra;

  const _ApplyResult({
    required this.added,
    required this.updated,
    required this.extra,
  });
}

String _normStatic(String title) {
  var t = title;
  t = t.replaceAll(RegExp(r'第[一二三四五六七八九十百千万零〇0-9０-９]+[章节部分篇讲]'), '');
  t = t.replaceAll(RegExp(r'[\s\-—_、，,。.：:；;（）()【】\[\]《》<>]'), '');
  return t;
}

String _computeChapterHashPure(
  List<Map<String, dynamic>> questions,
  String rcId,
  String subjectId,
  String bankIdentityId,
) {
  final lines = <String>[];
  for (final q in questions) {
    final row = YkbBankSyncService.questionRow(q, bankIdentityId, {
      'id': rcId,
      'parentId': subjectId,
    });
    lines.add('${q['id']}|${_rowHashPure(row)}');
  }
  lines.sort();
  return sha256.convert(utf8.encode('$rcId\n${lines.join('\n')}')).toString();
}

String _rowHashPure(Map<String, dynamic> row) {
  const excluded = {
    'cut_question',
    'user_answer',
    'chapter_id',
    'chapter_parent_id',
    'identity_id',
  };
  final keys = row.keys.where((k) => !excluded.contains(k)).toList()..sort();
  return sha256
      .convert(utf8.encode(keys.map((k) => '$k=${row[k] ?? ''}').join('\n')))
      .toString();
}
