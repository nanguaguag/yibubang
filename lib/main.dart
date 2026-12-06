import 'services/sync_cancellation.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'services/ykb_bank_smart_sync_service.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'screens/home_page.dart';
import 'common/app_shapes.dart';
import 'common/app_strings.dart';
import 'common/question_wheel_settings.dart';
import 'common/shortcut_config.dart';
import 'db/settings.dart';
import 'db/durable_sync_queue.dart';
import 'repositories/question_bank_repository.dart';
import 'widgets/reading_layout.dart';
import 'services/auth_service.dart';
import 'services/cloud_sync_service.dart';
import 'services/note_service.dart';
import 'services/ykb_pull_service.dart';
import 'services/ykb_sync_service.dart';
import 'services/bank_subscription_service.dart';
import 'widgets/font_controller.dart';
import 'widgets/theme_controller.dart';
import 'widgets/app_fullscreen_shortcut.dart';
import 'widgets/navigation_shortcuts.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
bool _windowsFontLoaded = false;

Future<void> _loadWindowsFonts() async {
  if (kIsWeb || !Platform.isWindows) return;
  try {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final fontsDir = Directory(p.join(exeDir, 'data', 'fonts'));
    if (!await fontsDir.exists()) return;

    const files = [
      'NotoSansSC-Regular.ttf',
      'NotoSansSC-Medium.ttf',
      'NotoSansSC-Bold.ttf',
    ];
    final loader = FontLoader('NotoSansSC');
    var count = 0;
    for (final name in files) {
      final file = File(p.join(fontsDir.path, name));
      if (await file.exists()) {
        loader.addFont(
          file.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
        );
        count++;
      }
    }
    if (count > 0) {
      await loader.load();
      _windowsFontLoaded = true;
    }
  } catch (e) {
    debugPrint('[startup] 加载 Windows 字体失败: $e');
  }
}

Future main() async {
  final swStartup = Stopwatch()..start();
  // Use sqflite on MacOS/iOS/Android.
  WidgetsFlutterBinding.ensureInitialized();
  await _loadWindowsFonts();
  if (kIsWeb) {
    // Use web implementation on the web.
    databaseFactory = databaseFactoryFfiWeb;
  } else {
    // Use ffi on Linux and Windows and MacOS.
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      databaseFactory = databaseFactoryFfi;
      sqfliteFfiInit();
    }
  }

  // 设置系统UI样式，透明小白条背景（沉浸式）
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      systemNavigationBarColor: Colors.transparent, // 设置小白条背景颜色透明
      systemNavigationBarIconBrightness: Brightness.dark, // 图标颜色（深色，适配浅色背景）
      systemNavigationBarDividerColor: Colors.transparent, // 分割线颜色透明
    ),
  );

  await initSettings();
  await ReadingLayoutController.instance.load();
  await ShortcutConfig.load();
  await QuestionWheelSettings.instance.load();
  await ThemeController.instance.recoverTheme();
  await FontController.instance.load();
  debugPrint('[startup] initSettings 完成(${swStartup.elapsedMilliseconds}ms)');
  WidgetsBinding.instance.addObserver(_SyncLifecycle());
  runApp(const Yibubang());
  debugPrint('[startup] runApp 完成(${swStartup.elapsedMilliseconds}ms)');

  // 题库目录包含 SQLite 完整性校验，不应阻塞 Flutter 首帧。
  // HomePage 会复用同一个初始化 Future，避免重复扫描。
  unawaited(_initializeQuestionBank());
}

Future<void> _initializeQuestionBank() async {
  final sw = Stopwatch()..start();
  try {
    await QuestionBankRepository().initialize();
    BankSubscriptionService.instance.start();
    debugPrint('[startup] 题库目录初始化完成(${sw.elapsedMilliseconds}ms)');

    // 题库初始化完成后，静默进行云端增量同步 (不阻塞主线程)
    final syncService = CloudSyncService.instance;
    await syncService.init();
    if (syncService.isConfigured && syncService.autoSync) {
      unawaited(syncService.sync(automatic: true));
    }

    // 后台静默处理医考帮离线同步队列
    unawaited(YkbSyncService.instance.processQueue());
    unawaited(NoteService.instance.processQueue());

    // 检查账号 Token 有效性；有效时顺带拉取医考帮云端做题记录
    unawaited(_checkAuthThenPull());
  } catch (error) {
    // 目录迁移失败时仍启动应用，让用户可以通过题库管理或备份恢复继续处理。
    debugPrint('题库目录初始化失败：$error');
  }
}

Future<void> _checkAuthThenPull() async {
  final result = await AuthService.instance.checkTokenValidity(
    promptRelogin: true,
  );
  if (result.isValid) {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('sync_ykb_silent') ?? true) {
      await YkbPullService.instance.pullForActiveBank();
    }
    unawaited(_silentBankSmartSync());
  }
}

class _SyncLifecycle with WidgetsBindingObserver {
  _SyncLifecycle() {
    SyncCancellation.settingsChanged.listen((change) {
      if (change.key == YkbBankSmartSyncService.keyEnabled) {
        _silentSmartSyncTimer?.cancel();
        if (change.enabled && SyncCancellation.foreground) {
          unawaited(_silentBankSmartSync());
        }
      }
      if (change.enabled && SyncCancellation.foreground) {
        if ({
          'sync_answers_to_ykb',
          'sync_cut_to_ykb',
          'sync_redo_to_ykb',
        }.contains(change.key)) {
          unawaited(YkbSyncService.instance.processQueue());
        }
        if (change.key == 'sync_notes_to_ykb') {
          unawaited(NoteService.instance.processQueue());
        }
      }
    });
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    SyncCancellation.setForeground(resumed);
    _silentSmartSyncTimer?.cancel();
    if (!resumed) {
      _silentSmartSyncRequested = false;
      DurableSyncQueue.cancelWakeups();
    } else {
      unawaited(_silentBankSmartSync());
      unawaited(YkbSyncService.instance.processQueue());
      unawaited(NoteService.instance.processQueue());
    }
  }
}

Timer? _silentSmartSyncTimer;
bool _silentSmartSyncRunning = false;
bool _silentSmartSyncRequested = false;

/// 静默执行一批题库智能增量同步；未完成时按实际剩余/退避时长续传。
Future<void> _silentBankSmartSync() async {
  if (_silentSmartSyncRunning) {
    _silentSmartSyncRequested = true;
    return;
  }
  _silentSmartSyncRunning = true;
  try {
    final task = SyncCancellation(
      settings: {YkbBankSmartSyncService.keyEnabled},
    );
    await task.run(_runSilentBankSmartSync);
  } on SyncCancelled {
    // 保留断点，重新启用或回到前台后继续。
  } catch (e) {
    debugPrint('[ykb-smart-sync] silent error: $e');
  } finally {
    _silentSmartSyncRunning = false;
    if (_silentSmartSyncRequested) {
      _silentSmartSyncRequested = false;
      if (SyncCancellation.foreground) {
        scheduleMicrotask(() => unawaited(_silentBankSmartSync()));
      }
    }
  }
}

Future<void> _runSilentBankSmartSync() async {
  final prefs = await SharedPreferences.getInstance();
  if (!(prefs.getBool('loggedin') ?? false)) return;
  if (!(prefs.getBool('sync_bank_smart_enabled') ?? true)) {
    return;
  }
  // 启动/续传之间加随机间隔，避免首屏和做题记录拉取同时打网络。
  await SyncCancellation.current!.delay(
    Duration(seconds: 15 + Random().nextInt(20)),
  );
  // 应用切入后台时暂停静默续传，避免后台争抢资源或被系统强杀
  if (!(prefs.getBool('loggedin') ?? false) ||
      !(prefs.getBool('sync_bank_smart_enabled') ?? true)) {
    return;
  }
  final lifecycle = WidgetsBinding.instance.lifecycleState;
  if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
    return;
  }
  final result = await YkbBankSmartSyncService.instance.run(
    deferInstallIfMore: true,
  );
  debugPrint('[ykb-smart-sync] ${result.summary}');
  if (result.permanentStop) return;
  Duration? nextDelay;
  if (result.retryAfterMs != null && result.retryAfterMs! > 0) {
    // 尊重退避时长，不再每 4 分钟无效轮询唤醒
    final ms = max(
      result.retryAfterMs!,
      const Duration(minutes: 4).inMilliseconds,
    );
    nextDelay = Duration(milliseconds: ms);
  } else if (result.isSuccess &&
      (result.directoryPending || result.remainingChapters > 0)) {
    nextDelay = const Duration(minutes: 4);
  }
  if (nextDelay != null) {
    _silentSmartSyncTimer?.cancel();
    _silentSmartSyncTimer = Timer(nextDelay, () {
      unawaited(_silentBankSmartSync());
    });
  }
}

/// 参照 cgfkr 设计系统构建主题：MD3 种子色 + 统一的形状令牌 + 全局动画控制。
ThemeData _buildTheme(Brightness brightness) {
  final seedColor = ThemeController.instance.effectiveSeedColor;
  final colorScheme = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
  );
  final String? fontFamily =
      FontController.instance.family ??
      (_windowsFontLoaded
          ? 'NotoSansSC'
          : (!kIsWeb && Platform.isWindows ? 'Microsoft YaHei UI' : null));
  return ThemeData(
    useMaterial3: true,
    fontFamily: fontFamily,
    fontFamilyFallback: [
      if (!kIsWeb && Platform.isWindows && _windowsFontLoaded) 'NotoSansSC',
      ...FontController.instance.fallback,
    ],
    // 统一页面转场为 Material 3，去除 iOS 风格滑入
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      },
    ),
    colorScheme: colorScheme,
    visualDensity: VisualDensity.adaptivePlatformDensity,
    appBarTheme: const AppBarTheme(
      toolbarHeight: 48,
      centerTitle: false,
      scrolledUnderElevation: 0,
    ),
    cardTheme: const CardThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(AppShapes.largeIncreased),
        ),
      ),
    ),
    dialogTheme: const DialogThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(AppShapes.extraLarge)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      constraints: BoxConstraints(maxWidth: 640),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppShapes.extraLarge),
        ),
      ),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      labelType: NavigationRailLabelType.all,
      groupAlignment: -1.0,
    ),
    chipTheme: const ChipThemeData(shape: StadiumBorder()),
    filledButtonTheme: const FilledButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder())),
    ),
    elevatedButtonTheme: const ElevatedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder())),
    ),
    outlinedButtonTheme: const OutlinedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder())),
    ),
    textButtonTheme: const TextButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder())),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppShapes.large),
      ),
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      shape: Border(),
      collapsedShape: Border(),
    ),
    navigationBarTheme: const NavigationBarThemeData(height: 64),
  );
}

class Yibubang extends StatelessWidget {
  const Yibubang({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        ThemeController.instance,
        FontController.instance,
      ]),
      builder: (context, _) {
        return MaterialApp(
          navigatorKey: rootNavigatorKey,
          builder: (context, child) => AppBackShortcut(
            navigatorKey: rootNavigatorKey,
            child: AppFullscreenShortcut(
              navigatorKey: rootNavigatorKey,
              child: child!,
            ),
          ),
          debugShowCheckedModeBanner: false,
          title: AppStrings.appTitle,
          theme: _buildTheme(Brightness.light),
          darkTheme: _buildTheme(Brightness.dark),
          themeMode: ThemeController.instance.themeMode,
          home: const HomePage(),
        );
      },
    );
  }
}
