import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:yibubang/db/cloud_outbox.dart';
import 'package:yibubang/db/database_helper.dart';
import 'package:yibubang/db/question_bank_manager.dart';
import 'package:yibubang/repositories/question_bank_repository.dart';
import 'package:yibubang/services/app_update_service.dart';
import 'package:yibubang/services/bank_creation_service.dart';
import 'package:yibubang/services/cloud_sync_service.dart';
import 'package:yibubang/services/ykb_bank_sync_service.dart';

// The Android installer is a test double. This exercises in-app update
// detection/download and on-disk app state, not PackageInstaller itself.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('中途取消更新不启动安装且清理临时文件', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('update-cancel-');
    addTearDown(() => dir.delete(recursive: true));
    final uri = Uri.parse('https://update.fixture.invalid/build.apk');
    final updater = AppUpdateService.androidFixture(
      manifestUri: uri,
      cacheDirectory: dir,
      install: (_) async => fail('取消后不能安装'),
    );
    final download = UpdateDownload();
    await http.runWithClient(
      () => expectLater(
        updater.downloadAndInstall(
          updateData: {
            'latest_app': '2.2.7',
            'assets': {'android': uri.toString()},
          },
          onProgress: (n, _) {
            if (n > 0) download.cancel();
          },
          download: download,
        ),
        throwsA(isA<HttpException>()),
      ),
      () => MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
    );
    expect(await dir.list().toList(), isEmpty);
  });

  test(
    'synthetic Android update leaves study and multi-device state intact',
    () => HttpOverrides.runZoned(
      () async {
        final root = await Directory.systemTemp.createTemp(
          'yib-update-fixture-',
        );
        final previousPath = await getDatabasesPath();
        addTearDown(() async {
          await DatabaseHelper().close();
          await QuestionBankDatabaseManager().closeAll();
          await UserDBHelper().close();
          await databaseFactory.setDatabasesPath(previousPath);
          await root.delete(recursive: true);
        });
        await databaseFactory.setDatabasesPath(p.join(root.path, 'databases'));
        final cache = await Directory(p.join(root.path, 'cache')).create();
        const owner = 'synthetic-learner';
        const device = 'synthetic-device-a';
        const fixtureToken = 'test-token-not-a-real-credential';
        const fixtureBank = 'fixture-bank';
        const fixtureQuestion = 'fixture-question';
        const fixtureNote = 'fixture-note';
        const fixtureActivity = 'fixture-attempt';
        SharedPreferences.setMockInitialValues({
          'cloud_sync_enabled': true,
          'cloud_sync_auto_sync': false,
          'cloud_sync_user_id': owner,
          'cloud_sync_device_id': device,
          'cloud_sync_device_token': fixtureToken,
          'cloud_sync_last_sync_time': 500,
        });
        void setVersion(String version, String build) {
          PackageInfo.setMockInitialValues(
            appName: 'Upgrade fixture',
            packageName: 'com.melonhu.yibubang.fixture',
            version: version,
            buildNumber: build,
            buildSignature: 'fixture',
          );
        }

        setVersion('2.2.6', '216');

        final bankFile =
            await BankCreationService(
              request: (_, _) async => {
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
              fetchChapter: (_, _) async => YkbChapterFetchResult(
                code: '200',
                message: '',
                questions: [
                  {'id': fixtureQuestion, 'title': 'Fixture bank question'},
                ],
              ),
            ).build(
              root: BankIdentityNode({'identity_id': '38', 'title': '医学'}, []),
              bankId: fixtureBank,
              name: 'Fixture bank',
              version: '1.0.0',
              directory: root,
            );
        final repository = QuestionBankRepository();
        final installed = await repository.importFile(bankFile.path);
        final bankBytes = await File(installed.localPath).readAsBytes();
        final oldDb = await UserDBHelper().database;
        await CloudOutbox.bind(oldDb, owner);
        await oldDb.insert('Question', {
          'id': fixtureQuestion,
          'user_answer': 'A',
          'status': 1,
        });
        await oldDb.insert('Activities', {
          'id': fixtureActivity,
          'title': 'Fixture attempt',
          'description': 'Synthetic answer history',
          'timestamp': 200,
          'bank_id': fixtureBank,
          'question_id': fixtureQuestion,
          'is_right': '1',
        });
        final attachment = File(p.join(root.path, 'fixture-note.png'));
        final attachmentBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII=',
        );
        await attachment.writeAsBytes(attachmentBytes);
        await oldDb.insert('Notes', {
          'id': fixtureNote,
          'question_id': fixtureQuestion,
          'content': 'Fixture note',
          'imgs': jsonEncode([
            {'local_path': attachment.path},
          ]),
          'timestamp': 300,
          'updated_at': 300,
        });
        await oldDb.insert('CloudPullCursor', {'owner': owner, 'cursor': 42});
        const stateTables = [
          'QuestionBank',
          'Question',
          'Activities',
          'Notes',
          'CloudSyncContext',
          'CloudPullCursor',
          'CloudOutbox',
        ];
        Future<Map<String, Object>> snapshot(Database db) async => {
          for (final table in stateTables) table: await db.query(table),
        };
        final baseline = await snapshot(oldDb);
        expect(baseline['CloudOutbox'], isNotEmpty);
        final syncBefore = await SharedPreferences.getInstance();
        expect(syncBefore.getString('cloud_sync_device_id'), device);

        final manifestUri = Uri.parse(
          'https://update.fixture.invalid/manifest.json',
        );
        final apkUri = Uri.parse(
          'https://update.fixture.invalid/new-build.apk',
        );
        final bytes = utf8.encode('Synthetic payload, not an installable APK');
        final requests = <Uri>[];
        var installerInvoked = false;
        final updater = AppUpdateService.androidFixture(
          manifestUri: manifestUri,
          cacheDirectory: cache,
          install: (path) async {
            expect(p.dirname(path), cache.path);
            expect(p.basename(path), 'new-build.apk');
            expect(await File(path).readAsBytes(), bytes);
            installerInvoked = true;
          },
        );
        final progress = <int>[];
        await http.runWithClient(
          () async {
            final update = await updater.checkUpdate();
            expect(update?['latest_app'], '2.2.7');
            await updater.downloadAndInstall(
              updateData: update!,
              onProgress: (received, _) => progress.add(received),
            );
            expect(installerInvoked, isTrue);
            expect(progress, [0, bytes.length]);
            // Simulate reopening the app after an OS package replacement: the
            // installer double does not touch the data directory or preferences.
            await UserDBHelper().close();
            await QuestionBankDatabaseManager().closeAll();
            await DatabaseHelper().close();
            setVersion('2.2.7', '217');
            expect(await updater.checkUpdate(), isNull);
          },
          () => MockClient((request) async {
            requests.add(request.url);
            if (request.url == manifestUri) {
              return http.Response(
                jsonEncode({
                  'latest_app': '2.2.7',
                  'assets': {'android': apkUri.toString()},
                }),
                200,
              );
            }
            if (request.url == apkUri) return http.Response.bytes(bytes, 200);
            fail('Unexpected update request: ${request.url}');
          }),
        );
        expect(requests, [manifestUri, apkUri, manifestUri]);
        final reopenedDb = await UserDBHelper().database;
        expect(await snapshot(reopenedDb), baseline);
        expect(await File(installed.localPath).readAsBytes(), bankBytes);
        expect(await attachment.readAsBytes(), attachmentBytes);
        expect(await CloudOutbox.pullCursor(reopenedDb, owner), 42);
        final syncAfter = CloudSyncService.instance;
        await syncAfter.init();
        expect(syncAfter.isConfigured, isTrue);
        expect(syncAfter.userId, owner);
        expect(syncAfter.deviceId, device);
        expect(syncAfter.deviceToken, fixtureToken);
        expect(syncAfter.lastSyncTime, 500);
        expect(syncAfter.autoSync, isFalse);
        // The mocked peer had one newer attempt. It acknowledges this device's
        // pending changes only after receiving them from the preserved queue.
        var syncRequests = 0;
        final peerSyncResult = await http.runWithClient(
          syncAfter.sync,
          () => MockClient((request) async {
            syncRequests++;
            expect(request.method, 'POST');
            expect(request.url.path, '/api/sync');
            expect(request.headers['Authorization'], 'Bearer $fixtureToken');
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['protocol'], 2);
            expect(body['pull_cursor'], 42);
            final mutations = (body['mutations'] as List).cast<Map>();
            final oldQueue = (baseline['CloudOutbox']! as List).cast<Map>();
            final accepted = oldQueue.map((row) => row['seq']).toList();
            expect(
              mutations.map((row) => row['seq']),
              unorderedEquals(accepted),
            );
            return http.Response(
              jsonEncode({
                'data': {
                  'protocol': 2,
                  'accepted_seqs': accepted,
                  'server_time': 750,
                  'next_cursor': 43,
                  'high_watermark': 43,
                  'has_more': false,
                  'pull_questions': [],
                  'pull_activities': [
                    {
                      'id': 'fixture-peer-attempt',
                      'title': 'Peer attempt',
                      'description': 'Synthetic peer record',
                      'timestamp': 700,
                      'bank_id': fixtureBank,
                      'question_id': fixtureQuestion,
                      'is_right': '0',
                    },
                  ],
                },
              }),
              200,
            );
          }),
        );
        expect(peerSyncResult.success, isTrue, reason: peerSyncResult.message);
        expect(syncRequests, 1);
        expect(peerSyncResult.pulledActivities, 1);
        expect(await CloudOutbox.pullCursor(reopenedDb, owner), 43);
        expect(await reopenedDb.query('CloudOutbox'), isEmpty);
        expect(
          (await reopenedDb.query('Activities')).map((row) => row['id']),
          unorderedEquals([fixtureActivity, 'fixture-peer-attempt']),
        );
        expect(await reopenedDb.query('Notes'), baseline['Notes']);
      },
      createHttpClient: (_) =>
          throw StateError('Real HTTP is disabled in this update fixture'),
    ),
  );
}
