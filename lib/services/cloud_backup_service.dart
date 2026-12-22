import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../db/database_helper.dart';
import '../db/record_sync_service.dart';
import '../db/user_database_coordinator.dart';
import '../models/cloud_backup.dart';
import 'cloud_sync_service.dart';
import 'sync_cancellation.dart';

// 顶层函数隔离闭包捕获。后台流式读取，主 Isolate 只接收压缩结果。
Future<(String, int, List<int>)> encodeSnapshotFile(String path) =>
    Isolate.run(() async {
      final file = File(path);
      final digest = await sha256.bind(file.openRead()).first;
      final bytes = await file
          .openRead()
          .transform(gzip.encoder)
          .fold<BytesBuilder>(
            BytesBuilder(copy: false),
            (buffer, chunk) => buffer..add(chunk),
          );
      return (digest.toString(), await file.length(), bytes.takeBytes());
    });

Future<List<int>> _decodeSnapshot(List<int> compressed, String checksum) =>
    Isolate.run(() {
      final bytes = gzip.decode(compressed);
      if (checksum.isNotEmpty && sha256.convert(bytes).toString() != checksum) {
        throw StateError('校验和不匹配，备份文件可能损坏');
      }
      return bytes;
    });

/// 先在用户库协调区内确认 WAL 已完整合并并复制快照，压缩与上传不占锁。
Future<(String, int, List<int>)> encodeUserSnapshot() async {
  final temp = await Directory.systemTemp.createTemp('ybb-snapshot-');
  try {
    final snapshot = await UserDatabaseCoordinator.instance.run(() async {
      final db = await UserDBHelper().database;
      final result = await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      if (result.single.values.first != 0) throw StateError('用户库正被占用，请稍后重试');
      return File(db.path).copy(p.join(temp.path, 'user_data.sqlite'));
    });
    await SyncCancellation.checkpoint();
    return await encodeSnapshotFile(snapshot.path);
  } finally {
    await temp.delete(recursive: true);
  }
}

/// Cloudflare R2 整库冷备快照管理服务
class CloudBackupService extends ChangeNotifier {
  static final CloudBackupService instance = CloudBackupService._internal();
  CloudBackupService._internal();

  static const String keyAutoEnabled = 'cloud_backup_auto_enabled';
  static const String keyMaxRetained = 'cloud_backup_max_retained';
  static const String keyIntervalDays = 'cloud_backup_interval_days';
  static const String keyLastBackupTime = 'cloud_backup_last_time';

  static const int defaultMaxRetained = 10;
  static const int defaultIntervalDays = 7;

  bool _isBackingUp = false;
  bool _isRestoring = false;
  bool get isBackingUp => _isBackingUp;
  bool get isRestoring => _isRestoring;

  String? _lastError;
  String? get lastError => _lastError;

  /// 获取自动备份开关（默认不开启）
  Future<bool> getAutoEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(keyAutoEnabled) ?? false;
  }

  /// 设置自动备份开关
  Future<void> setAutoEnabled(bool enabled) async {
    if (!enabled) SyncCancellation.settingDisabled(keyAutoEnabled);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(keyAutoEnabled, enabled);
    if (enabled) SyncCancellation.settingEnabled(keyAutoEnabled);
    notifyListeners();
  }

  /// 获取保留备份快照数量（默认 10 条）
  Future<int> getMaxRetained() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(keyMaxRetained) ?? defaultMaxRetained;
  }

  /// 设置保留备份快照数量
  Future<void> setMaxRetained(int count) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(keyMaxRetained, count.clamp(1, 50));
    notifyListeners();
  }

  /// 获取自动备份周期天数（默认 7 天/每周）
  Future<int> getIntervalDays() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(keyIntervalDays) ?? defaultIntervalDays;
  }

  /// 设置自动备份周期天数
  Future<void> setIntervalDays(int days) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(keyIntervalDays, days.clamp(1, 30));
    notifyListeners();
  }

  /// 获取上次备份时间戳
  Future<int> getLastBackupTime() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(keyLastBackupTime) ?? 0;
  }

  /// 检查并按需执行周期性冷备份
  Future<void> checkAndRunAutoBackup() async {
    final token = CloudSyncService.instance.deviceToken;
    final task = SyncCancellation(
      settings: {keyAutoEnabled, 'cloud_sync_auto_sync'},
      stillValid: () => CloudSyncService.instance.deviceToken == token,
    );
    try {
      await task.run(_checkAndRunAutoBackup);
    } on SyncCancelled {
      // 未发出的自动备份留待下一次；不把暂停记作上传错误。
    }
  }

  Future<void> _checkAndRunAutoBackup() async {
    final autoEnabled = await getAutoEnabled();
    if (!autoEnabled) return;

    final syncService = CloudSyncService.instance;
    if (!syncService.isConfigured) return;

    final lastTime = await getLastBackupTime();
    final intervalDays = await getIntervalDays();
    final now = DateTime.now().millisecondsSinceEpoch;

    final diffMs = now - lastTime;
    final intervalMs = intervalDays * 24 * 60 * 60 * 1000;

    if (diffMs >= intervalMs) {
      debugPrint('[CloudBackupService] 触发自动周期性 R2 冷备...');
      await createBackup();
    }
  }

  /// 执行整库 SQLite 冷备并上传至 Cloudflare R2
  Future<BackupResult> createBackup() async {
    final syncService = CloudSyncService.instance;
    if (!syncService.isConfigured) {
      return const BackupResult(success: false, message: '请先登录云同步账号');
    }
    if (_isBackingUp || _isRestoring) {
      return const BackupResult(success: false, message: '正在备份中，请稍候');
    }

    _isBackingUp = true;
    _lastError = null;
    notifyListeners();

    try {
      await SyncCancellation.checkpoint();
      final token = syncService.deviceToken;
      final (rawSha256, rawSize, compressedBytes) = await encodeUserSnapshot();
      await SyncCancellation.checkpoint();
      if (token != syncService.deviceToken) throw StateError('云同步账号已切换');

      final now = DateTime.now().millisecondsSinceEpoch;
      final maxRetained = await getMaxRetained();

      // 4. 上传至 Cloudflare Worker R2 端点 (支持主备容灾轮询)
      final deviceToken = token ?? '';
      http.StreamedResponse? streamedResponse;
      String responseBody = '';
      Object? lastEx;

      for (final base in syncService.endpoints) {
        await SyncCancellation.checkpoint();
        final serverUrl = base.replaceAll(RegExp(r'/+$'), '');
        if (token != syncService.deviceToken) throw StateError('云同步账号已切换');
        final uploadUri = Uri.parse('$serverUrl/api/backup/upload');
        final request = http.Request('POST', uploadUri)
          ..headers.addAll({
            'Authorization': 'Bearer $deviceToken',
            'Content-Type': 'application/gzip',
            'X-Backup-Checksum': rawSha256,
            'X-Backup-Timestamp': now.toString(),
            'X-Backup-Size': rawSize.toString(),
            'X-Max-Retained': maxRetained.toString(),
          })
          ..bodyBytes = compressedBytes;

        final client = http.Client();
        try {
          // deadline 覆盖响应正文，不能只限制收到响应头的时间。
          final received = await (() async {
            final res = await client.send(request);
            final body = await res.stream.bytesToString();
            return (res, body);
          })().timeout(const Duration(seconds: 60));
          final res = received.$1;
          responseBody = received.$2;
          if (res.statusCode == 200) {
            streamedResponse = res;
            break;
          } else {
            String errMsg = '上传备份失败 (HTTP ${res.statusCode})';
            try {
              final errJson = jsonDecode(responseBody);
              if (errJson['message'] != null) errMsg = errJson['message'];
            } catch (_) {}
            lastEx = StateError(errMsg);
          }
        } catch (e) {
          lastEx = e is Exception ? e : Exception(e.toString());
        } finally {
          client.close();
        }
      }

      if (streamedResponse == null) {
        throw lastEx ?? StateError('所有备份端点上传均失败');
      }

      final respJson = jsonDecode(responseBody);
      final data = respJson['data'] as Map<String, dynamic>? ?? {};

      final snapshot = BackupSnapshot(
        key: data['key']?.toString() ?? '',
        filename: data['filename']?.toString() ?? '$now.sqlite.gz',
        size: compressedBytes.length,
        timestamp: now,
        checksum: rawSha256,
      );

      // 5. 记录备份时间
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(keyLastBackupTime, now);

      debugPrint('[CloudBackupService] R2 整库备份成功: ${snapshot.filename} (${snapshot.sizeLabel})');
      return BackupResult(
        success: true,
        message: '备份成功 (${snapshot.sizeLabel})',
        snapshot: snapshot,
      );
    } on SyncCancelled {
      return const BackupResult(success: false, message: '自动备份已暂停');
    } catch (e) {
      _lastError = e.toString();
      debugPrint('[CloudBackupService] 备份异常: $e');
      return BackupResult(success: false, message: '备份失败: $e');
    } finally {
      _isBackingUp = false;
      notifyListeners();
    }
  }

  /// 获取 R2 云端备份快照列表
  Future<List<BackupSnapshot>> listBackups() async {
    final syncService = CloudSyncService.instance;
    if (!syncService.isConfigured) return [];

    final deviceToken = syncService.deviceToken ?? '';
    for (final base in syncService.endpoints) {
      final serverUrl = base.replaceAll(RegExp(r'/+$'), '');
      final uri = Uri.parse('$serverUrl/api/backup/list');
      try {
        final res = await http.get(uri, headers: {
          'Authorization': 'Bearer $deviceToken',
        }).timeout(const Duration(seconds: 15));

        if (res.statusCode == 200) {
          final json = jsonDecode(utf8.decode(res.bodyBytes));
          final list = json['data']?['backups'] as List? ?? [];
          return list.map((e) => BackupSnapshot.fromJson(e as Map<String, dynamic>)).toList();
        }
      } catch (_) {}
    }
    return [];
  }

  /// 从 R2 下载并整库还原覆盖本地数据库（具有防损回滚保护）
  Future<bool> restoreBackup(String filename) async {
    final syncService = CloudSyncService.instance;
    if (!syncService.isConfigured) return false;
    if (_isRestoring || _isBackingUp) return false;

    _isRestoring = true;
    _lastError = null;
    notifyListeners();

    try {
      final deviceToken = syncService.deviceToken ?? '';
      http.Response? res;
      for (final base in syncService.endpoints) {
        final serverUrl = base.replaceAll(RegExp(r'/+$'), '');
        final uri = Uri.parse('$serverUrl/api/backup/download/$filename');
        try {
          final resp = await http.get(uri, headers: {
            'Authorization': 'Bearer $deviceToken',
          }).timeout(const Duration(seconds: 60));
          if (resp.statusCode == 200) {
            res = resp;
            break;
          }
        } catch (_) {}
      }

      if (res == null || res.statusCode != 200) {
        throw StateError('下载备份失败');
      }

      final expectedChecksum = res.headers['x-backup-checksum'] ?? '';
      final compressedBytes = res.bodyBytes;

      final bytes = await _decodeSnapshot(compressedBytes, expectedChecksum);
      if (deviceToken != syncService.deviceToken) throw StateError('云同步账号已切换');
      return await RecordSyncService.replaceDatabaseBytes(bytes);
    } catch (e) {
      _lastError = e.toString();
      debugPrint('[CloudBackupService] 恢复备份失败: $e');
      return false;
    } finally {
      _isRestoring = false;
      notifyListeners();
    }
  }

  /// 删除 R2 云端的指定快照
  Future<bool> deleteBackup(String filename) async {
    final syncService = CloudSyncService.instance;
    if (!syncService.isConfigured) return false;

    final deviceToken = syncService.deviceToken ?? '';
    for (final base in syncService.endpoints) {
      final serverUrl = base.replaceAll(RegExp(r'/+$'), '');
      final uri = Uri.parse('$serverUrl/api/backup/$filename');
      try {
        final res = await http.delete(uri, headers: {
          'Authorization': 'Bearer $deviceToken',
        }).timeout(const Duration(seconds: 15));
        if (res.statusCode == 200) return true;
      } catch (_) {}
    }
    return false;
  }
}
