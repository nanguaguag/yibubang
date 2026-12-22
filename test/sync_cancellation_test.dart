import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/common/request.dart';
import 'package:yibubang/services/sync_cancellation.dart';
import 'package:yibubang/services/cloud_backup_service.dart';
import 'package:yibubang/services/cloud_sync_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SyncCancellation.setForeground(true);
    SharedPreferences.setMockInitialValues({'loggedin': true, 'user_id': 'u'});
  });
  tearDown(() => SyncCancellation.setForeground(true));

  test('请求凭据不回写业务参数，超大错误响应不进入诊断缓存', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('token', 'test-token');
    await prefs.setString('secret', 'test-secret');
    const params = {'question_id': 'test'};
    final result = await http.runWithClient(
      () => basicReq('/write', params),
      () => MockClient((req) async {
        expect(req.bodyFields['token'], 'test-token');
        return http.Response('x' * 65537, 503);
      }),
    );
    expect(result['code'], 'http_error');
    expect(result.containsKey('raw_response'), isFalse);
    expect(params.keys, ['question_id']);
  });

  test('同一同步任务复用读取连接，写入与下一任务独立', () async {
    var clients = 0;
    await http.runWithClient(
      () async {
        await SyncCancellation().run(() async {
          await basicReq('/first', {}, method: 'GET');
          await basicReq('/second', {}, method: 'GET');
          expect(clients, 1);
          await basicReq('/write', {});
          expect(clients, 2);
        });
        await SyncCancellation().run(
          () => basicReq('/third', {}, method: 'GET'),
        );
        expect(clients, 3);
      },
      () {
        clients++;
        return MockClient((_) async => http.Response('{"code":200}', 200));
      },
    );
  });

  test('同域并发读取单独超时，另一请求仍能完成', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    var clients = 0;
    await http.runWithClient(
      () async {
        await SyncCancellation().run(() async {
          final slow = basicReq('/slow', {}, method: 'GET');
          await started.future;
          await expectLater(
            basicReq(
              '/timeout',
              {},
              method: 'GET',
              timeout: const Duration(milliseconds: 10),
            ),
            throwsA(isA<TimeoutException>()),
          );
          expect(clients, 2);
          response.complete(http.Response('{"code":200}', 200));
          expect((await slow)['code'], 200);
        });
      },
      () {
        clients++;
        return MockClient((req) {
          if (req.url.path.endsWith('/slow')) started.complete();
          return response.future;
        });
      },
    );
  });

  test('自动冷备独立登记取消状态，后台不启动数据库或网络工作', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('cloud_sync_enabled', true);
    await prefs.setString('cloud_sync_user_id', 'cloud-u');
    await prefs.setString('cloud_sync_device_token', 'token');
    await prefs.setBool(CloudBackupService.keyAutoEnabled, true);
    await CloudSyncService.instance.init();
    expect(CloudSyncService.instance.isConfigured, true);
    var backupStateChanges = 0;
    void observe() => backupStateChanges++;
    CloudBackupService.instance.addListener(observe);
    SyncCancellation.setForeground(false);
    try {
      await http.runWithClient(
        () => CloudBackupService.instance.checkAndRunAutoBackup(),
        () => MockClient((_) async => throw StateError('后台不应发包')),
      );
    } finally {
      CloudBackupService.instance.removeListener(observe);
    }
    expect(backupStateChanges, 0);
    expect(prefs.getInt(CloudBackupService.keyLastBackupTime), isNull);
  });

  test('关闭开关终止在途读取并禁止后续工作', () async {
    final entered = Completer<void>();
    final response = Completer<http.Response>();
    final task = SyncCancellation(settings: {'sync_bank_smart_enabled'});
    var reachedWrite = false;
    await http.runWithClient(
      () async {
        final work = task.run(() async {
          await basicReq('/allquestion/question/list', {});
          reachedWrite = true;
        });
        final assertion = expectLater(work, throwsA(isA<SyncCancelled>()));
        await entered.future;
        SyncCancellation.settingDisabled('sync_bank_smart_enabled');
        await assertion;
        response.complete(http.Response('{"code":200,"data":[]}', 200));
      },
      () => MockClient((_) {
        entered.complete();
        return response.future;
      }),
    );
    expect(reachedWrite, false);
  });

  test('后台暂停自动任务，手动任务仍可执行，账号变化阻止提交', () async {
    final automatic = SyncCancellation();
    final entered = Completer<void>();
    final release = Completer<void>();
    final work = automatic.run(() async {
      entered.complete();
      await release.future;
      await SyncCancellation.checkpoint();
    });
    final assertion = expectLater(work, throwsA(isA<SyncCancelled>()));
    await entered.future;
    SyncCancellation.setForeground(false);
    release.complete();
    await assertion;
    await SyncCancellation(automatic: false).run(() async {});
    final prefs = await SharedPreferences.getInstance();
    final ownerTask = SyncCancellation(owner: 'u', automatic: false);
    await prefs.setString('user_id', 'v');
    await expectLater(ownerTask.check(), throwsA(isA<SyncCancelled>()));
  });
}
