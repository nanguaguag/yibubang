import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../common/github_proxy.dart';
import '../common/version_utils.dart';
import 'windows_update_installer.dart';

/// 绑定单次安装包下载，关闭对话框时只终止自己的请求。
class UpdateDownload {
  http.Client? _client;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _client?.close();
  }

  void _check() {
    if (_cancelled) throw const HttpException('下载已取消');
  }
}

/// 应用检查更新与下载安装管理服务
class AppUpdateService {
  static final AppUpdateService _instance = AppUpdateService._internal();
  factory AppUpdateService() => _instance;
  AppUpdateService._internal()
    : _fixtureManifestUri = null,
      _fixtureCache = null,
      _fixtureInstall = null;

  /// Run the normal update path with no production endpoints or OS installer.
  @visibleForTesting
  AppUpdateService.androidFixture({
    required Uri manifestUri,
    required Directory cacheDirectory,
    required Future<void> Function(String path) install,
  }) : _fixtureManifestUri = manifestUri,
       _fixtureCache = cacheDirectory,
       _fixtureInstall = install;

  final Uri? _fixtureManifestUri;
  final Directory? _fixtureCache;
  final Future<void> Function(String path)? _fixtureInstall;

  int? _cachedBuildNumber;
  int? get cachedBuildNumber => _cachedBuildNumber;

  /// 检测当前 Android 运行环境 ABI 架构
  /// 优先使用 dart:ffi Abi.current() 探测，若无法直接获得，结合 split-per-abi buildNumber 偏移判定：
  /// - 2000+: arm64-v8a
  /// - 1000+: armeabi-v7a
  /// - 3000+: x86_64
  static String? detectAndroidAbi({Abi? currentAbi, int? buildNumber}) {
    Abi? abi = currentAbi;
    if (abi == null) {
      try {
        abi = Abi.current();
      } catch (_) {
        abi = null;
      }
    }

    if (abi == Abi.androidArm64) return 'arm64-v8a';
    if (abi == Abi.androidArm) return 'armeabi-v7a';
    if (abi == Abi.androidX64) return 'x86_64';

    if (buildNumber != null) {
      if (buildNumber >= 3000 && buildNumber < 4000) return 'x86_64';
      if (buildNumber >= 2000 && buildNumber < 3000) return 'arm64-v8a';
      if (buildNumber >= 1000 && buildNumber < 2000) return 'armeabi-v7a';
    }

    return null;
  }

  /// 检查是否存在新版本
  Future<Map<String, dynamic>?> checkUpdate() async {
    final info = await PackageInfo.fromPlatform();
    final currentVersion = info.version;
    _cachedBuildNumber = int.tryParse(info.buildNumber);

    Map<String, dynamic>? manifest;
    // 多源轮询容错：优先使用用户配置的源，若受限或失败自动尝试备用镜像、jsDelivr CDN 与官方直连
    final fixtureManifestUri = _fixtureManifestUri;
    final candidateUrls = fixtureManifestUri == null
        ? await GitHubProxyConfig.getCandidateManifestUrls()
        : [fixtureManifestUri.toString()];
    for (final url in candidateUrls) {
      try {
        manifest = await _fetchManifest(url);
        debugPrint('[AppUpdateService] 成功通过清单源拉取更新: $url');
        break;
      } catch (e) {
        debugPrint('[AppUpdateService] 清单源拉取失败 ($url): $e，尝试备用源...');
      }
    }

    if (manifest == null) return null;

    final latestVersion = manifest['latest_app']?.toString();
    if (latestVersion == null || latestVersion.isEmpty) return null;

    if (VersionUtils.hasNewerVersion(latestVersion, currentVersion)) {
      return manifest;
    }
    return null;
  }

  Future<Map<String, dynamic>> _fetchManifest(String url) async {
    final response = await http
        .get(
          Uri.parse(url),
          headers: GitHubProxyConfig.defaultHeaders,
        )
        .timeout(const Duration(seconds: 8));

    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('更新清单格式不合法');
    }
    return decoded;
  }

  /// 获取对应平台的直链下载地址（支持 Android 架构智能选择 arm64-v8a / armeabi-v7a / x86_64 专用包）
  static String resolvePlatformDownloadUrl(
    Map<String, dynamic> updateData, {
    String? androidAbiOverride,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
    bool? isMacOSOverride,
    bool? isLinuxOverride,
    int? buildNumber,
  }) {
    final version = VersionUtils.cleanVersion(
        updateData['latest_app']?.toString() ?? 'latest');
    final assets = updateData['assets'] as Map<String, dynamic>?;

    final bool isAndroid;
    final bool isWindows;
    final bool isMacOS;
    final bool isLinux;

    if (isAndroidOverride != null ||
        isWindowsOverride != null ||
        isMacOSOverride != null ||
        isLinuxOverride != null) {
      isAndroid = isAndroidOverride ?? false;
      isWindows = isWindowsOverride ?? false;
      isMacOS = isMacOSOverride ?? false;
      isLinux = isLinuxOverride ?? false;
    } else {
      isAndroid = Platform.isAndroid;
      isWindows = Platform.isWindows;
      isMacOS = Platform.isMacOS;
      isLinux = Platform.isLinux;
    }

    String? directUrl;
    if (isAndroid) {
      final abi =
          androidAbiOverride ?? detectAndroidAbi(buildNumber: buildNumber);
      if (abi == 'arm64-v8a') {
        directUrl = assets?['android_arm64']?.toString() ??
            assets?['android']?.toString() ??
            'https://github.com/nanguaguag/yibubang/releases/download/v$version/yibubang-v$version-android-arm64-v8a.apk';
      } else if (abi == 'armeabi-v7a') {
        directUrl = assets?['android_armv7']?.toString() ??
            assets?['android']?.toString() ??
            'https://github.com/nanguaguag/yibubang/releases/download/v$version/yibubang-v$version-android-armeabi-v7a.apk';
      } else if (abi == 'x86_64') {
        directUrl = assets?['android_x86_64']?.toString() ??
            assets?['android']?.toString() ??
            'https://github.com/nanguaguag/yibubang/releases/download/v$version/yibubang-v$version-android-x86_64.apk';
      } else {
        directUrl = assets?['android']?.toString() ??
            'https://github.com/nanguaguag/yibubang/releases/download/v$version/yibubang-v$version-android.apk';
      }
    } else if (isWindows) {
      directUrl = assets?['windows']?.toString() ??
          'https://github.com/nanguaguag/yibubang/releases/download/v$version/yibubang-v$version-windows-x64.zip';
    } else if (isMacOS) {
      directUrl = assets?['macos']?.toString() ??
          'https://github.com/nanguaguag/yibubang/releases/download/v$version/yibubang-v$version-macos.zip';
    } else if (isLinux) {
      directUrl = assets?['linux']?.toString() ??
          'https://github.com/nanguaguag/yibubang/releases/download/v$version/yibubang-v$version-linux-x64.tar.gz';
    } else {
      directUrl = updateData['latest_app_url']?.toString() ??
          'https://github.com/nanguaguag/yibubang/releases/';
    }

    return directUrl;
  }

  /// 下载安装包并在完成后拉起安装程序
  Future<void> downloadAndInstall({
    required Map<String, dynamic> updateData,
    required void Function(int received, int? total) onProgress,
    UpdateDownload? download,
  }) async {
    final isAndroidFixture = _fixtureInstall != null;
    final rawUrl = resolvePlatformDownloadUrl(
      updateData,
      buildNumber: _cachedBuildNumber,
      isAndroidOverride: isAndroidFixture ? true : null,
    );
    final acceleratedUrl = await GitHubProxyConfig.resolveDownloadUrl(rawUrl);

    if (!isAndroidFixture && !kIsWeb && Platform.isWindows) {
      await WindowsUpdateInstaller().installRelease(
        Uri.parse(rawUrl),
        downloadUri: Uri.parse(acceleratedUrl),
        onProgress: onProgress,
      );
      exit(0);
    }

    download?._check();
    final client = http.Client();
    download?._client = client;
    try {
      final request = http.Request('GET', Uri.parse(acceleratedUrl));
      request.headers.addAll(GitHubProxyConfig.defaultHeaders);
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));

      if (response.statusCode != 200) {
        throw HttpException('下载失败：HTTP ${response.statusCode}');
      }

      final contentLength = response.contentLength;
      final uriPath = Uri.parse(rawUrl).path;
      final extension = p.extension(uriPath);
      final rawBaseName = p.basename(uriPath);
      final fileName = rawBaseName.isNotEmpty
          ? rawBaseName
          : 'yibubang_v${updateData['latest_app']}$extension';

      Directory tempDir;
      if (isAndroidFixture || Platform.isAndroid) {
        tempDir = _fixtureCache ?? await getTemporaryDirectory();
      } else {
        tempDir = (await getDownloadsDirectory()) ??
            (await getApplicationDocumentsDirectory());
      }

      final filePath = p.join(tempDir.path, fileName);
      final partial = File(
        '$filePath.${DateTime.now().microsecondsSinceEpoch}.part',
      );
      late final File file;
      try {
        var received = 0;
        onProgress(0, contentLength);
        final stream = response.stream.timeout(const Duration(seconds: 30)).map(
          (chunk) {
            download?._check();
            received += chunk.length;
            onProgress(received, contentLength);
            return chunk;
          },
        );
        // addStream 提供写入背压，在完整接收之前保留原来的下载文件。
        final sink = partial.openWrite();
        try {
          await sink.addStream(stream);
          await sink.flush();
        } finally {
          await sink.close();
        }
        download?._check();
        if (received == 0 ||
            (contentLength != null && received != contentLength)) {
          throw const HttpException('安装包下载不完整');
        }
        file = await partial.rename(filePath);
      } finally {
        if (await partial.exists()) await partial.delete();
      }
      download?._check();

      final fixtureInstall = _fixtureInstall;
      if (fixtureInstall != null) {
        await fixtureInstall(filePath);
        return;
      }

      // 如果是 macOS 平台，优先自动解压替换目标 App 并自动平滑重启
      if (Platform.isMacOS) {
        final success = await installMacOSUpdateAndRestart(file);
        if (success) {
          return;
        }
      }

      // 拉起安装程序或打开下载的文件（非 macOS 平台或 macOS 自动替换回退）
      final result = await OpenFilex.open(filePath);
      if (result.type != ResultType.done) {
        debugPrint('[AppUpdateService] 拉起安装返回结果: ${result.message}');
      }
    } finally {
      download?._client = null;
      client.close();
    }
  }

  /// 获取当前运行的 macOS .app 目录路径
  static String? findRunningMacOSAppPath() {
    if (!Platform.isMacOS) return null;
    try {
      var current = File(Platform.resolvedExecutable).parent;
      while (current.path != current.parent.path) {
        if (current.path.endsWith('.app')) {
          return current.path;
        }
        current = current.parent;
      }
    } catch (_) {}
    return null;
  }

  /// macOS 自动解压更新包、原子替换目标 App 并自动平滑重启
  static Future<bool> installMacOSUpdateAndRestart(File zipFile) async {
    if (!Platform.isMacOS) return false;

    // 1. 确定目标被替换的应用路径（如果当前运行在 .app 中则替换当前运行的 app，否则默认替换 /Applications/yibubang.app）
    final targetAppPath =
        findRunningMacOSAppPath() ?? '/Applications/yibubang.app';

    // 2. 创建临时解压目录
    final tempDir =
        await Directory.systemTemp.createTemp('yibubang_macos_update_');
    try {
      // 3. 使用 macOS 系统原生 ditto 工具解压 zip，完整保留权限、扩展属性与软链接
      final dittoRes = await Process.run('/usr/bin/ditto', [
        '-xk',
        zipFile.path,
        tempDir.path,
      ]);
      if (dittoRes.exitCode != 0) {
        debugPrint('[AppUpdateService] ditto 解压失败: ${dittoRes.stderr}');
        return false;
      }

      // 4. 找到解压出来的 .app 目录
      String? extractedAppPath;
      await for (final entity in tempDir.list()) {
        if (entity is Directory && entity.path.endsWith('.app')) {
          extractedAppPath = entity.path;
          break;
        }
      }

      if (extractedAppPath == null) {
        debugPrint('[AppUpdateService] 解压目录未找到 .app: ${tempDir.path}');
        return false;
      }

      // 5. 生成后台 detached 重启维护脚本
      final scriptFile = File(p.join(tempDir.path, 'update_and_restart.sh'));
      final scriptContent = '''#!/bin/bash
PID=\$1
TARGET_APP="\$2"
NEW_APP="\$3"
TEMP_DIR="\$4"

# 等待旧进程完全退出（最多等 10 秒）
for i in {1..50}; do
  if ! kill -0 "\$PID" 2>/dev/null; then
    break
  fi
  sleep 0.2
done

# 清理历史旧备份
rm -rf "\$TARGET_APP.old" 2>/dev/null || true

# 移动旧版本到备份目录
if [ -e "\$TARGET_APP" ]; then
  mv "\$TARGET_APP" "\$TARGET_APP.old" 2>/dev/null || true
fi

# 将新版本移入目标位置
mv "\$NEW_APP" "\$TARGET_APP"

# 清理旧版本备份与解压临时文件
rm -rf "\$TARGET_APP.old" 2>/dev/null || true
rm -rf "\$TEMP_DIR" 2>/dev/null || true

# 清除 macOS 隔离属性，防止弹出“无法打开”安全警告
xattr -rd com.apple.quarantine "\$TARGET_APP" 2>/dev/null || true

# 重新启动新版本应用
open -n "\$TARGET_APP"
''';
      await scriptFile.writeAsString(scriptContent, flush: true);
      await Process.run('/bin/chmod', ['+x', scriptFile.path]);

      // 6. 以 detached 模式启动后台替换重启脚本
      await Process.start(
        '/bin/bash',
        [
          scriptFile.path,
          pid.toString(),
          targetAppPath,
          extractedAppPath,
          tempDir.path,
        ],
        mode: ProcessStartMode.detached,
      );

      // 7. 短暂等待确保脚本已被操作系统调度，随后退出当前进程以允许文件替换
      Future.delayed(const Duration(milliseconds: 300), () {
        exit(0);
      });

      return true;
    } catch (e) {
      debugPrint('[AppUpdateService] macOS 自动替换重启异常: $e');
      return false;
    }
  }

  /// 弹出统一的应用更新对话框（包含「取消」、「应用内下载」、「浏览器打开」三个按钮）
  Future<void> showUpdateDialog(
    BuildContext context,
    Map<String, dynamic> updateData,
  ) async {
    final latestVersion = updateData['latest_app'] ?? '';
    final updateInfo = updateData['update_info']?.toString() ?? '发现新版本，请及时更新。';
    final browserUrl = updateData['latest_app_url']?.toString() ??
        'https://github.com/nanguaguag/yibubang/releases/';

    final targetAbi = Platform.isAndroid
        ? detectAndroidAbi(buildNumber: _cachedBuildNumber)
        : null;

    UpdateDownload? active;
    bool isDownloading = false;
    double progress = 0.0;
    String downloadBtnText = targetAbi != null ? '应用内下载 ($targetAbi)' : '应用内下载';
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text('应用更新 (v$latestVersion)'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(updateInfo),
                    if (targetAbi != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primaryContainer
                              .withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.memory,
                              size: 16,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '适配架构包: $targetAbi',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onPrimaryContainer,
                                    fontWeight: FontWeight.bold,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (isDownloading) ...[
                      const SizedBox(height: 16),
                      LinearProgressIndicator(
                          value: progress > 0 ? progress : null),
                      const SizedBox(height: 6),
                      Text(
                        '下载进度: ${(progress * 100).toStringAsFixed(1)}%',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                // 按钮 1：取消
                TextButton(
                  onPressed: isDownloading && Platform.isWindows
                      ? null
                      : () {
                          active?.cancel();
                          Navigator.of(dialogCtx).pop();
                        },
                  child: const Text('取消'),
                ),
                // 按钮 2：应用内下载 (带 0% -> 100% 动态变化)
                ElevatedButton(
                  onPressed: isDownloading
                      ? null
                      : () async {
                          setDialogState(() {
                            isDownloading = true;
                            progress = 0.0;
                            downloadBtnText = '0%';
                          });

                          final download = active = UpdateDownload();
                          try {
                            await downloadAndInstall(
                              download: download,
                              updateData: updateData,
                              onProgress: (received, total) {
                                if (!context.mounted || download._cancelled) {
                                  return;
                                }
                                if (total != null && total > 0) {
                                  final p = received / total;
                                  setDialogState(() {
                                    progress = p.clamp(0.0, 1.0);
                                    downloadBtnText =
                                        '${(progress * 100).toInt()}%';
                                  });
                                }
                              },
                            );
                            if (!context.mounted || download._cancelled) return;
                            setDialogState(() {
                              downloadBtnText = Platform.isMacOS
                                  ? '100% (正在重启)'
                                  : '100% (拉起安装)';
                              isDownloading = false;
                            });
                          } catch (e) {
                            if (!context.mounted || download._cancelled) return;
                            debugPrint('[AppUpdateService] 应用内下载异常: $e');
                            setDialogState(() {
                              isDownloading = false;
                              downloadBtnText = '重试下载';
                            });
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('下载失败：$e')),
                              );
                            }
                          }
                        },
                  child: Text(downloadBtnText),
                ),
                // 按钮 3：浏览器打开
                TextButton(
                  onPressed: isDownloading
                      ? null
                      : () async {
                          Navigator.of(dialogCtx).pop();
                          final uri = Uri.parse(browserUrl);
                          if (await canLaunchUrl(uri)) {
                            await launchUrl(uri);
                          }
                        },
                  child: const Text('浏览器打开'),
                ),
              ],
            );
          },
        );
      },
    ).whenComplete(() => active?.cancel());
  }
}
