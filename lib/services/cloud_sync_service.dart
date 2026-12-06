import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../db/data_transfer.dart';
import '../db/question_bank_manager.dart';
import '../db/cloud_outbox.dart';
import '../db/database_helper.dart';
import 'cloud_backup_service.dart';
import 'sync_cancellation.dart';
import 'sync_debug_log.dart';

/// 云服务健康检查状态
class HealthCheckResult {
  final bool isHealthy;
  final int latencyMs;
  final String message;

  const HealthCheckResult({
    required this.isHealthy,
    required this.latencyMs,
    required this.message,
  });
}

/// 云同步配对码信息
class PairingCodeInfo {
  final String code;
  final int expiresAt;
  final int expiresInSeconds;

  PairingCodeInfo({
    required this.code,
    required this.expiresAt,
    required this.expiresInSeconds,
  });

  bool get isExpired => DateTime.now().millisecondsSinceEpoch >= expiresAt;
}

/// 同步执行结果
class SyncResult {
  final bool success;
  final String? message;
  final int pushedActivities;
  final int pushedQuestions;
  final int pulledActivities;
  final int pulledQuestions;
  final DateTime syncTime;

  SyncResult({
    required this.success,
    this.message,
    this.pushedActivities = 0,
    this.pushedQuestions = 0,
    this.pulledActivities = 0,
    this.pulledQuestions = 0,
    DateTime? syncTime,
  }) : syncTime = syncTime ?? DateTime.now();

  @override
  String toString() {
    if (!success) return '同步失败：$message';
    return '同步完成：上传流水 $pushedActivities 条、题目 $pushedQuestions 道；'
        '拉取流水 $pulledActivities 条、题目 $pulledQuestions 道';
  }
}

/// 做题记录云端增量同步服务 (单例)
class CloudSyncService extends ChangeNotifier {
  static final CloudSyncService instance = CloudSyncService._internal();
  CloudSyncService._internal();

  // 线上端点：主域名 + 备用域名（容灾降级）
  static const String primaryEndpoint = 'https://yibubang.melonhu.com';
  static const String fallbackEndpoint =
      'https://yibubang-sync-server.1448424184.workers.dev';

  // SharedPreferences Keys
  static const String _keyEnabled = 'cloud_sync_enabled';
  static const String _keyUserId = 'cloud_sync_user_id';
  static const String _keyDeviceId = 'cloud_sync_device_id';
  static const String _keyDeviceToken = 'cloud_sync_device_token';
  static const String _keyDeviceName = 'cloud_sync_device_name';
  static const String _keyPassphrase = 'cloud_sync_passphrase';
  static const String _keyLastSyncTime = 'cloud_sync_last_sync_time';
  static const String _keyAutoSync = 'cloud_sync_auto_sync';
  static const String _keyCachedPairCode = 'cloud_sync_cached_pair_code';
  static const String _keyCachedPairExpiresAt =
      'cloud_sync_cached_pair_expires_at';

  bool _initialized = false;
  bool _isSyncing = false;
  String? _lastError;

  bool _enabled = false;
  String? _userId;
  String? _deviceId;
  String? _deviceToken;
  String? _deviceName;
  String? _passphrase;
  int _lastSyncTime = 0;
  bool _autoSync = true;
  final ValueNotifier<int> _dataRevision = ValueNotifier<int>(0);

  /// 仅已落库的拉取数据使页面失效；连接状态及配置通知仍使用原 ChangeNotifier。
  ValueListenable<int> get dataRevision => _dataRevision;

  bool get isInitialized => _initialized;
  bool get isSyncing => _isSyncing;
  bool get isConfigured =>
      _enabled &&
      _userId != null &&
      _userId!.isNotEmpty &&
      _deviceToken != null &&
      _deviceToken!.isNotEmpty;

  bool get enabled => _enabled;
  String? get userId => _userId;
  String? get deviceId => _deviceId;
  String? get deviceToken => _deviceToken;
  List<String> get endpoints => [primaryEndpoint, fallbackEndpoint];
  String? get deviceName => _deviceName ?? _defaultDeviceName();
  String? get passphrase => _passphrase;
  int get lastSyncTime => _lastSyncTime;
  bool get autoSync => _autoSync;
  String? get lastError => _lastError;

  DateTime? get lastSyncDateTime => _lastSyncTime > 0
      ? DateTime.fromMillisecondsSinceEpoch(_lastSyncTime)
      : null;

  /// 初始化并加载本地配置
  Future<void> init() async {
    if (_initialized) return;
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_keyEnabled) ?? false;
    _userId = prefs.getString(_keyUserId);
    _deviceId = prefs.getString(_keyDeviceId);
    _deviceToken = prefs.getString(_keyDeviceToken);
    _deviceName = prefs.getString(_keyDeviceName);
    _passphrase = prefs.getString(_keyPassphrase);
    _lastSyncTime = prefs.getInt(_keyLastSyncTime) ?? 0;
    _autoSync = prefs.getBool(_keyAutoSync) ?? true;
    _initialized = true;
    notifyListeners();
  }

  /// 服务端健康检查探针
  Future<HealthCheckResult> checkHealth() async {
    final sw = Stopwatch()..start();
    try {
      final res = await _request('/api/health', method: 'GET');
      sw.stop();
      final status = res['status']?.toString();
      if (status == 'ok') {
        return HealthCheckResult(
          isHealthy: true,
          latencyMs: sw.elapsedMilliseconds,
          message: '运行正常 (${sw.elapsedMilliseconds}ms)',
        );
      }
      return HealthCheckResult(
        isHealthy: false,
        latencyMs: sw.elapsedMilliseconds,
        message: '状态异常: $status',
      );
    } catch (e) {
      sw.stop();
      return HealthCheckResult(
        isHealthy: false,
        latencyMs: sw.elapsedMilliseconds,
        message: '连接失败: $e',
      );
    }
  }

  /// 设置自动同步开关
  Future<void> setAutoSync(bool value) async {
    if (!value) SyncCancellation.settingDisabled(_keyAutoSync);
    _autoSync = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAutoSync, value);
    if (value) SyncCancellation.settingEnabled(_keyAutoSync);
    notifyListeners();
  }

  /// 修改本地设备名称
  Future<void> setDeviceName(String name) async {
    _deviceName = name;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyDeviceName, name);
    notifyListeners();
  }

  /// 首次启用云同步：注册当前设备为新用户（主设备）
  Future<bool> registerCurrentDevice({String? deviceName}) async {
    final dName = deviceName ?? _deviceName ?? _defaultDeviceName();
    try {
      final res = await _request(
        '/api/device/register',
        method: 'POST',
        body: {'device_name': dName},
      );

      final data = res['data'] as Map<String, dynamic>;
      _userId = data['user_id'] as String?;
      _deviceId = data['device_id'] as String?;
      _deviceToken = data['device_token'] as String?;
      _passphrase = data['sync_passphrase'] as String?;
      _deviceName = dName;
      _enabled = true;
      _lastSyncTime = 0; // 重置游标，以便初次把本地做题记录完整推送到云端
      _lastError = null;

      await _persistConfig();
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// 生成临时 6 位数字配对码 (有效时限 10 分钟)
  Future<PairingCodeInfo> createPairingCode() async {
    if (!isConfigured) {
      throw StateError('当前设备尚未绑定云同步，无法生成配对码');
    }

    final res = await _request('/api/pair/create', method: 'POST', auth: true);

    final data = res['data'] as Map<String, dynamic>;
    final info = PairingCodeInfo(
      code: data['code'].toString(),
      expiresAt: (data['expires_at'] as num).toInt(),
      expiresInSeconds: (data['expires_in_seconds'] as num?)?.toInt() ?? 600,
    );

    // 持久化保存到本地，退出重进页面不丢失
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyCachedPairCode, info.code);
    await prefs.setInt(_keyCachedPairExpiresAt, info.expiresAt);

    return info;
  }

  /// 获取当前活跃且未过期的配对码（优先本地持久化，辅以服务端回查）
  Future<PairingCodeInfo?> getActivePairingCode() async {
    if (!isConfigured) return null;
    final prefs = await SharedPreferences.getInstance();
    final cachedCode = prefs.getString(_keyCachedPairCode);
    final cachedExpiresAt = prefs.getInt(_keyCachedPairExpiresAt) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;

    if (cachedCode != null && cachedCode.isNotEmpty && cachedExpiresAt > now) {
      final remaining = ((cachedExpiresAt - now) / 1000).ceil();
      return PairingCodeInfo(
        code: cachedCode,
        expiresAt: cachedExpiresAt,
        expiresInSeconds: remaining,
      );
    }

    // 若本地没有，向服务端查询当前设备签发的活跃配对码
    try {
      final res = await _request('/api/pair/active', method: 'GET', auth: true);
      final data = res['data'];
      if (data != null && data is Map<String, dynamic>) {
        final info = PairingCodeInfo(
          code: data['code'].toString(),
          expiresAt: (data['expires_at'] as num).toInt(),
          expiresInSeconds: (data['expires_in_seconds'] as num).toInt(),
        );
        await prefs.setString(_keyCachedPairCode, info.code);
        await prefs.setInt(_keyCachedPairExpiresAt, info.expiresAt);
        return info;
      }
    } catch (_) {}

    return null;
  }

  /// 新设备输入配对码进行认领兑换
  Future<bool> claimPairingCode(String code, {String? deviceName}) async {
    final dName = deviceName ?? _deviceName ?? _defaultDeviceName();
    try {
      final res = await _request(
        '/api/pair/claim',
        method: 'POST',
        body: {'code': code.trim(), 'device_name': dName},
      );

      final data = res['data'] as Map<String, dynamic>;
      _userId = data['user_id'] as String?;
      _deviceId = data['device_id'] as String?;
      _deviceToken = data['device_token'] as String?;
      _passphrase = data['sync_passphrase'] as String?;
      _deviceName = dName;
      _enabled = true;
      _lastSyncTime = 0; // 从 0 开始同步，完整拉取主设备的做题记录
      _lastError = null;

      await _persistConfig();
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// 使用备份恢复口令恢复绑定并找回进度
  Future<bool> restoreWithPassphrase(
    String passphrase, {
    String? deviceName,
  }) async {
    final dName = deviceName ?? _deviceName ?? _defaultDeviceName();
    try {
      final res = await _request(
        '/api/pair/restore-passphrase',
        method: 'POST',
        body: {
          'passphrase': passphrase.trim().toUpperCase(),
          'device_name': dName,
        },
      );

      final data = res['data'] as Map<String, dynamic>;
      _userId = data['user_id'] as String?;
      _deviceId = data['device_id'] as String?;
      _deviceToken = data['device_token'] as String?;
      _passphrase = data['sync_passphrase'] as String?;
      _deviceName = dName;
      _enabled = true;
      _lastSyncTime = 0;
      _lastError = null;

      await _persistConfig();
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// 执行双向增量同步 (Push & Pull)
  Future<SyncResult> sync({bool force = false, bool automatic = false}) async {
    final owner = _userId;
    final token = _deviceToken;
    final task = SyncCancellation(
      settings: automatic ? {_keyAutoSync} : {},
      automatic: automatic,
      stillValid: () => _userId == owner && _deviceToken == token,
    );
    try {
      return await task.run(() => _sync(force: force));
    } on SyncCancelled {
      return SyncResult(success: false, message: '同步已暂停');
    }
  }

  Future<SyncResult> _sync({bool force = false}) async {
    if (!isConfigured) {
      return SyncResult(success: false, message: '未开启云同步');
    }
    if (_isSyncing) {
      return SyncResult(success: false, message: '正在同步中，请稍候');
    }

    _isSyncing = true;
    _lastError = null;
    notifyListeners();
    unawaited(SyncDebugLog.instance.record('医不帮多端同步 · 开始'));

    var mergedData = false;
    void trackCommittedData(Map<String, dynamic> page) {
      mergedData =
          mergedData ||
          (page['pull_questions'] as List).isNotEmpty ||
          (page['pull_activities'] as List).isNotEmpty ||
          (page['pull_deleted_activities'] as List? ?? const []).isNotEmpty ||
          (page['pull_flashcards'] as List? ?? const []).isNotEmpty ||
          (page['pull_deleted_flashcards'] as List? ?? const []).isNotEmpty ||
          (page['pull_spaced_items'] as List? ?? const []).isNotEmpty ||
          (page['pull_review_plans'] as List? ?? const []).isNotEmpty ||
          (page['pull_notes'] as List? ?? const []).isNotEmpty ||
          (page['pull_deleted_notes'] as List? ?? const []).isNotEmpty ||
          (page['pull_saved_comments'] as List? ?? const []).isNotEmpty ||
          (page['pull_deleted_saved_comments'] as List? ?? const []).isNotEmpty;
    }

    try {
      final userDb = await UserDBHelper().database;
      final prefs = await SharedPreferences.getInstance();

      // 上传只使用事务内变更序号；服务端时间只用于展示/旧拉取协议。
      final owner = _userId!;
      await CloudOutbox.bind(userDb, owner);
      var cursor = await CloudOutbox.pullCursor(userDb, owner, reset: force);
      final through = await CloudOutbox.upperBound(userDb, owner);
      var after = 0;
      var totalQuestions = 0;
      var totalActivities = 0;
      var pulledActivities = 0;
      var pulledQuestions = 0;
      final affectedBankIds = <String>{};
      void trackPage(Map<String, dynamic> page) {
        final activities = page['pull_activities'] as List;
        pulledActivities += activities.length;
        pulledQuestions += (page['pull_questions'] as List).length;
        affectedBankIds.addAll(
          activities.map((a) => a['bank_id']?.toString()).whereType<String>(),
        );
      }

      final pendingPage = await CloudOutbox.pendingPage(userDb, owner);
      if (pendingPage != null) {
        await CloudOutbox.mergePageBatched(
          userDb,
          owner,
          pendingPage,
          pendingPage['_previous'] as int,
          onChunkCommitted: () => trackCommittedData(pendingPage),
        );
        trackPage(pendingPage);
        cursor = await CloudOutbox.pullCursor(userDb, owner);
      }
      int serverTime = 0;
      int batchLimit = 500;
      do {
        await SyncCancellation.checkpoint();
        final chunk = await CloudOutbox.page(
          userDb,
          owner,
          after,
          through,
          limit: batchLimit,
        );
        final mutations = <Map<String, Object?>>[];
        for (final entry in chunk) {
          mutations.add(await CloudOutbox.mutation(userDb, entry));
        }
        final hasMorePush =
            chunk.isNotEmpty && (chunk.last['seq'] as int) < through;
        final Map<String, dynamic> res;
        try {
          res = await _request(
            '/api/sync',
            method: 'POST',
            auth: true,
            timeout: const Duration(seconds: 45),
            body: {
              'protocol': 2,
              'pull_cursor': cursor,
              'mutations': mutations,
              if (hasMorePush) 'push_only': true,
            },
          );
        } catch (e) {
          final isRetryableBatchError =
              e is TimeoutException ||
              (e is HttpException &&
                  (e.message.contains('HTTP 500') ||
                      e.message.contains('HTTP 502') ||
                      e.message.contains('HTTP 503') ||
                      e.message.contains('HTTP 504')));
          if (isRetryableBatchError && chunk.length > 100 && batchLimit > 100) {
            batchLimit = batchLimit >= 400 ? 150 : 50;
            debugPrint('[cloud-sync] 批次过大触发服务端限制，自动缩减单批大小至 $batchLimit 条重试...');
            continue;
          }
          rethrow;
        }
        final data = res['data'] as Map<String, dynamic>;
        if (data['protocol'] != 2 || data['accepted_seqs'] is! List) {
          throw const FormatException('云同步服务需升级至协议 v2，待上传数据已保留');
        }
        serverTime = (data['server_time'] as num).toInt();
        await userDb.transaction(
          (tx) => CloudOutbox.acknowledge(
            tx,
            owner,
            chunk.map((e) => e['seq'] as int).toList(),
            data['accepted_seqs'] as List,
          ),
        );
        if (data['push_only'] != true && data['next_cursor'] != null) {
          await CloudOutbox.mergePageBatched(
            userDb,
            owner,
            data,
            cursor,
            onChunkCommitted: () => trackCommittedData(data),
          );
          trackCommittedData(data);
          cursor = data['next_cursor'] as int;
          while (data['has_more'] == true) {
            await SyncCancellation.checkpoint();
            final response = await _request(
              '/api/sync',
              method: 'POST',
              auth: true,
              timeout: const Duration(seconds: 45),
              body: {
                'protocol': 2,
                'mutations': [],
                'pull_cursor': cursor,
                'high_watermark': data['high_watermark'],
              },
            );
            final page = response['data'] as Map<String, dynamic>;
            await CloudOutbox.mergePageBatched(
              userDb,
              owner,
              page,
              cursor,
              onChunkCommitted: () => trackCommittedData(page),
            );
            trackCommittedData(page);
            cursor = page['next_cursor'] as int;
            trackPage(page);
            data['has_more'] = page['has_more'];
          }
          trackPage(data);
        }
        totalQuestions += chunk.where((e) => e['kind'] == 'question').length;
        totalActivities += chunk.where((e) => e['kind'] == 'activity').length;
        after = chunk.isEmpty ? through : chunk.last['seq'] as int;
      } while (after < through);

      // 每个小事务内由 QuestionProjection 触发器增量维护计数。
      // 仅补建缺失/过期投影；已有同源投影只检查指纹，避免同步后再整库重算。
      if (pulledQuestions > 0) {
        if (affectedBankIds.isEmpty) {
          final active = prefs.getString('activeBankId');
          if (active != null && active.isNotEmpty) affectedBankIds.add(active);
        }
        for (final bank in affectedBankIds) {
          await SyncCancellation.checkpoint();
          try {
            await ensureQuestionCountProjection(
              bank,
              bankPath: await QuestionBankDatabaseManager().pathFor(bank),
            );
          } catch (e) {
            debugPrint('[cloud-sync] 重算题库 $bank 统计跳过: $e');
          }
        }
      }

      // 5. 更新本地同步游标
      _lastSyncTime = serverTime;
      await prefs.setInt(_keyLastSyncTime, _lastSyncTime);

      // 6. 检查并按需在后台执行 R2 整库周期冷备
      await SyncCancellation.checkpoint();
      unawaited(CloudBackupService.instance.checkAndRunAutoBackup());

      final result = SyncResult(
        success: true,
        pushedActivities: totalActivities,
        pushedQuestions: totalQuestions,
        pulledActivities: pulledActivities,
        pulledQuestions: pulledQuestions,
        syncTime: DateTime.fromMillisecondsSinceEpoch(
          serverTime > 0 ? serverTime : DateTime.now().millisecondsSinceEpoch,
        ),
      );

      debugPrint('[cloud-sync] $result');
      unawaited(SyncDebugLog.instance.record('医不帮多端同步 · $result'));
      return result;
    } catch (e, stackTrace) {
      final message = e.toString();
      _lastError = message;
      if (e is SyncCancelled) {
        unawaited(SyncDebugLog.instance.record('医不帮多端同步 · 已暂停'));
        return SyncResult(success: false, message: message);
      }
      debugPrint('[cloud-sync] 同步异常: ${e.runtimeType}');
      final sqliteCode = e is DatabaseException ? e.getResultCode() : null;
      unawaited(
        SyncDebugLog.instance.recordError(
          area: '医不帮多端同步',
          action: '执行多端同步',
          error: e,
          stackTrace: stackTrace,
          sqliteCode: sqliteCode,
        ),
      );
      return SyncResult(success: false, message: message);
    } finally {
      _isSyncing = false;
      // 后续页失败时，之前已提交的页仍需刷新；每次同步最多失效一次。
      if (mergedData) _dataRevision.value++;
      notifyListeners();
    }
  }

  /// 重置拉取游标重新对齐云端；已确认的本地变更不重复上传。
  Future<void> resetSyncCursor() async {
    _lastSyncTime = 0;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyLastSyncTime);
    if (_userId != null) {
      await CloudOutbox.pullCursor(
        await UserDBHelper().database,
        _userId!,
        reset: true,
      );
    }
    notifyListeners();
  }

  /// 解绑当前设备云同步
  Future<void> unbind() async {
    _enabled = false;
    _userId = null;
    _deviceId = null;
    _deviceToken = null;
    _passphrase = null;
    _lastSyncTime = 0;
    _lastError = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyEnabled);
    await prefs.remove(_keyUserId);
    await prefs.remove(_keyDeviceId);
    await prefs.remove(_keyDeviceToken);
    await prefs.remove(_keyPassphrase);
    await prefs.remove(_keyLastSyncTime);
    await prefs.remove(_keyCachedPairCode);
    await prefs.remove(_keyCachedPairExpiresAt);

    notifyListeners();
  }

  // ------------------------------------------------------------------
  // 内部辅助方法
  // ------------------------------------------------------------------
  Future<void> _persistConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyEnabled, _enabled);
    if (_userId != null) await prefs.setString(_keyUserId, _userId!);
    if (_deviceId != null) await prefs.setString(_keyDeviceId, _deviceId!);
    if (_deviceToken != null) {
      await prefs.setString(_keyDeviceToken, _deviceToken!);
    }
    if (_deviceName != null) {
      await prefs.setString(_keyDeviceName, _deviceName!);
    }
    if (_passphrase != null) {
      await prefs.setString(_keyPassphrase, _passphrase!);
    }
    await prefs.setInt(_keyLastSyncTime, _lastSyncTime);
  }

  Future<Map<String, dynamic>> _request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    bool auth = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final endpoints = [primaryEndpoint, fallbackEndpoint];
    Exception? lastEx;

    for (final base in endpoints) {
      final sw = Stopwatch()..start();
      final uri = Uri.parse('$base$path');
      try {
        debugPrint(
          '[cloud-sync] 发起请求: $method $uri (超时设置: ${timeout.inSeconds}s)',
        );
        final headers = <String, String>{
          'Content-Type': 'application/json; charset=utf-8',
        };
        if (auth && _deviceToken != null) {
          headers['Authorization'] = 'Bearer $_deviceToken';
        }

        await SyncCancellation.checkpoint();
        final http.Response res;
        final client = http.Client();
        final task = SyncCancellation.current;
        try {
          if (method == 'POST') {
            Object? requestBody;
            if (body != null) {
              final rawBytes = utf8.encode(jsonEncode(body));
              if (rawBytes.length > 16 * 1024) {
                final compressed = gzip.encode(rawBytes);
                headers['Content-Encoding'] = 'gzip';
                requestBody = compressed;
                debugPrint(
                  '[cloud-sync] 启用 GZip 压缩: ${rawBytes.length}B -> ${compressed.length}B',
                );
              } else {
                requestBody = rawBytes;
              }
            }
            final pending = client
                .post(uri, headers: headers, body: requestBody)
                .timeout(timeout);
            res = task == null
                ? await pending
                : await task.read(pending, client.close);
          } else {
            final pending = client.get(uri, headers: headers).timeout(timeout);
            res = task == null
                ? await pending
                : await task.read(pending, client.close);
          }
        } finally {
          client.close();
        }

        sw.stop();
        debugPrint(
          '[cloud-sync] 请求完成: $method $uri [${res.statusCode}] 耗时 ${sw.elapsedMilliseconds}ms',
        );

        if (res.statusCode >= 200 && res.statusCode < 300) {
          final decoded = jsonDecode(utf8.decode(res.bodyBytes));
          if (decoded is Map<String, dynamic>) {
            return decoded;
          }
          throw const FormatException('服务端返回的非有效 JSON 格式');
        } else {
          final rawBody = utf8.decode(res.bodyBytes);
          debugPrint(
            '[cloud-sync] 服务端响应非 2xx: HTTP ${res.statusCode}, 原始内容: $rawBody',
          );
          try {
            final errJson = jsonDecode(rawBody);
            final msg = errJson['message'] ?? errJson['error'] ?? rawBody;
            throw HttpException('HTTP ${res.statusCode}: $msg');
          } catch (e) {
            if (e is HttpException) rethrow;
            throw HttpException('请求失败: HTTP ${res.statusCode} ($rawBody)');
          }
        }
      } on SyncCancelled {
        rethrow;
      } on HttpException catch (e) {
        sw.stop();
        // 关键：服务端明确返回了 HTTP 状态码（如 401 鉴权失败、500 服务端报错等）
        // 此时表明主节点网络连通正常，重试备用节点（同一个服务）毫无意义且会导致国内长时间挂起超时
        debugPrint(
          '[cloud-sync] 服务端响应错误 ($uri, 耗时 ${sw.elapsedMilliseconds}ms): $e',
        );
        rethrow;
      } on SocketException catch (e) {
        sw.stop();
        lastEx = e;
        debugPrint(
          '[cloud-sync] 网络连接异常 ($uri, 耗时 ${sw.elapsedMilliseconds}ms): $e',
        );
        continue;
      } on TimeoutException catch (e) {
        sw.stop();
        lastEx = e;
        debugPrint(
          '[cloud-sync] 请求超时 ($uri, 耗时 ${sw.elapsedMilliseconds}ms): $e',
        );
        continue;
      } catch (e) {
        sw.stop();
        lastEx = e is Exception ? e : Exception(e.toString());
        debugPrint(
          '[cloud-sync] 未知异常 ($uri, 耗时 ${sw.elapsedMilliseconds}ms): $e',
        );
        continue;
      }
    }

    throw lastEx ?? const HttpException('无法连接到云同步服务器，请检查网络设置');
  }

  static String _defaultDeviceName() {
    if (Platform.isAndroid) return 'Android 设备';
    if (Platform.isIOS) return 'iPhone / iPad';
    if (Platform.isMacOS) return 'Mac 设备';
    if (Platform.isWindows) return 'Windows 电脑';
    if (Platform.isLinux) return 'Linux 电脑';
    return '我的设备';
  }
}
