import '../services/sync_cancellation.dart';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../common/app_strings.dart';
import '../common/platform_adaptive.dart';
import '../common/github_proxy.dart';
import '../common/question_wheel_settings.dart';
import '../common/shortcut_config.dart';
import '../db/data_transfer.dart';
import '../db/record_sync_service.dart';
import '../repositories/question_search_repository.dart';
import '../services/app_update_service.dart';
import '../services/auth_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/note_service.dart';
import '../services/sync_debug_log.dart';
import '../services/course_sync_actions.dart';
import '../services/ykb_sync_service.dart';
import '../widgets/common/info_card.dart';
import '../widgets/common/styled_tile.dart';
import '../widgets/theme_controller.dart';
import '../widgets/bank_subscription_settings.dart';
import '../widgets/ai_search_settings.dart';
import '../widgets/info_hint_banner.dart';
import 'about_page.dart';
import 'bottom_nav_settings_page.dart';
import 'cloud_sync_page.dart';
import 'developer_page.dart';
import 'font_settings_page.dart';
import 'question_sections_page.dart';
import 'sync_debug_log_page.dart';
import 'set_duration_page.dart';
import 'set_theme_color_page.dart';
import 'shortcut_settings_page.dart';
import 'typography_settings_page.dart';

enum _UpdateCheckState { idle, checking, hasUpdate, latest }

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  /// 获取“复习笔记时先做一次题”的设置状态（默认 false，直接看笔记自评）
  static Future<bool> getReviewNoteWithQuestion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_SettingsPageState.keyReviewNoteWithQuestion) ?? false;
  }

  /// 获取“闪卡 3D 翻转动效”设置状态（默认 true，开启三维物理景深翻牌动画）
  static Future<bool> getFlashcard3DFlipEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_SettingsPageState.keyFlashcard3DFlip) ?? true;
  }

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late SharedPreferences _prefs;
  bool _loaded = false;

  // 检查更新状态
  _UpdateCheckState _updateCheckState = _UpdateCheckState.idle;
  Map<String, dynamic>? _updateData;

  // 通用设置
  bool acceptUpdate = true;
  bool autoResume = false;
  int mode = 0; // 默认刷题模式，对应 AppStrings.modesList
  double fontScale = 1.0; // 刷题字号缩放比例
  bool developerModeEnabled = false;
  bool syncDebugLogEnabled = false;
  String selectedProxyName = '直连 (官方 GitHub)';

  // 医考帮云端同步设置
  bool showYkbReloginPrompt = true;
  bool syncAnswersToYkb = true;
  bool syncCutToYkb = true;
  bool syncReviewAnswersToYkb = true;
  bool syncReviewCutToYkb = true;
  bool syncNotesToYkb = true;
  bool syncRedoToYkb = true;

  // 医考帮拉取同步设置
  bool syncYkbProgressEnabled = true;
  bool syncYkbSilent = false;
  bool syncYkbJitter = false;
  bool syncYkbPacing = false;

  // 题库智能增量同步
  bool smartBankSyncEnabled = true;
  String spacedAlgorithm = 'sm2';
  bool reviewNoteWithQuestion = false;
  bool flashcard3DFlip = true;

  static const String keyAcceptUpdate = 'accept_update';
  static const String keyAutoResume = 'autoResume';
  static const String keySpacedAlgorithm = 'spaced_algorithm';
  static const String keyReviewNoteWithQuestion = 'review_note_with_question';
  static const String keyFlashcard3DFlip = 'flashcard_3d_flip';
  static const String keySyncAnswersToYkb = 'sync_answers_to_ykb';
  static const String keySyncCutToYkb = 'sync_cut_to_ykb';
  static const String keySyncReviewAnswersToYkb =
      YkbSyncService.keySyncReviewAnswersToYkb;
  static const String keySyncReviewCutToYkb =
      YkbSyncService.keySyncReviewCutToYkb;
  static const String keySyncNotesToYkb = 'sync_notes_to_ykb';
  static const String keySyncRedoToYkb = 'sync_redo_to_ykb';
  static const String keySyncYkbProgressEnabled = 'sync_ykb_progress_enabled';
  static const String keySyncYkbSilent = 'sync_ykb_silent';
  static const String keySyncYkbJitter = 'sync_ykb_jitter_enabled';
  static const String keySyncYkbPacing = 'sync_ykb_pacing_enabled';
  static const String keySmartBankSync = 'sync_bank_smart_enabled';

  static const List<double> _fontScales = [0.85, 1.0, 1.15, 1.3];
  static const List<String> _fontScaleLabels = ['小', '标准', '大', '特大'];

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    _prefs = await SharedPreferences.getInstance();
    await CourseSyncActions.instance.load();

    acceptUpdate = _prefs.getBool(keyAcceptUpdate) ?? true;
    autoResume = _prefs.getBool(keyAutoResume) ?? false;
    showYkbReloginPrompt =
        _prefs.getBool(AuthService.showReloginPromptKey) ?? true;
    syncNotesToYkb = _prefs.getBool(keySyncNotesToYkb) ?? true;
    syncCutToYkb = _prefs.getBool(keySyncCutToYkb) ?? true;
    syncReviewAnswersToYkb = _prefs.getBool(keySyncReviewAnswersToYkb) ?? true;
    syncReviewCutToYkb = _prefs.getBool(keySyncReviewCutToYkb) ?? true;
    syncRedoToYkb = _prefs.getBool(keySyncRedoToYkb) ?? true;
    syncAnswersToYkb =
        _prefs.getBool(keySyncAnswersToYkb) ??
        _prefs.getBool('questionUpload') ??
        true;
    syncYkbProgressEnabled = _prefs.getBool(keySyncYkbProgressEnabled) ?? true;
    syncYkbSilent = _prefs.getBool(keySyncYkbSilent) ?? false;
    syncYkbJitter = _prefs.getBool(keySyncYkbJitter) ?? false;
    syncYkbPacing = _prefs.getBool(keySyncYkbPacing) ?? false;
    smartBankSyncEnabled = _prefs.getBool(keySmartBankSync) ?? true;
    spacedAlgorithm = _prefs.getString(keySpacedAlgorithm) ?? 'sm2';
    reviewNoteWithQuestion = _prefs.getBool(keyReviewNoteWithQuestion) ?? false;
    flashcard3DFlip = _prefs.getBool(keyFlashcard3DFlip) ?? true;
    mode = _prefs.getInt('mode') ?? 0;
    fontScale = _normalizeFontScale(_prefs.getDouble('fontScale') ?? 1.0);
    developerModeEnabled =
        _prefs.getBool(AppStrings.keyDeveloperModeEnabled) ?? false;
    syncDebugLogEnabled = _prefs.getBool(SyncDebugLog.enabledKey) ?? false;
    selectedProxyName = await GitHubProxyConfig.getSelectedName();
    await CloudSyncService.instance.init();

    if (!mounted) return;
    setState(() {
      _loaded = true;
    });
  }

  double _normalizeFontScale(double value) {
    double closest = _fontScales.first;
    double minDiff = (_fontScales.first - value).abs();
    for (final s in _fontScales) {
      final diff = (s - value).abs();
      if (diff < minDiff) {
        minDiff = diff;
        closest = s;
      }
    }
    return closest;
  }

  Future<void> _setBool(String key, bool value) async {
    if (!value) SyncCancellation.settingDisabled(key);
    await _prefs.setBool(key, value);
    if (value) SyncCancellation.settingEnabled(key);
  }

  // ------------------------------------------------------------------
  // 重新统计
  // ------------------------------------------------------------------
  Future<void> _confirmRebuild() {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text("重新统计"),
          content: const Text(
            "由于开发者之前对数据库的了解非常稀烂，"
            "2.0.0版本的刷题数出现了各种各样的问题（详见issue#9）"
            "如果出现章节正确数和错误数不正确，请点击下方的确认按钮，统计完后请重启本应用。"
            "确认按钮也会同步修复统计页缺失的历史刷题记录（作答时间将平均分摊到一年内）。",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text("取消"),
            ),
            TextButton(
              onPressed: () async {
                try {
                  await rebuildQuestionCount();
                  await repairActivities();
                } catch (error, stack) {
                  debugPrint('[重新统计] 异常: $error');
                  debugPrint('$stack');
                }
                if (!dialogContext.mounted) return;
                Navigator.of(dialogContext).pop();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('做题数量与统计已更新'),
                    duration: Duration(seconds: 1),
                  ),
                );
              },
              child: const Text("确认"),
            ),
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------------
  // 做题记录导出 / 导入
  // ------------------------------------------------------------------
  Future<void> _exportRecords() async {
    try {
      final path = await RecordSyncService.exportRecords();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(path == null ? '导出已取消' : '已导出到：$path'),
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      debugPrint('[record-sync] 导出异常: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('导出失败：$e')));
    }
  }

  Future<void> _importRecords() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '导入做题记录',
        type: FileType.custom,
        allowedExtensions: ['zip', 'sqlite', 'db'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return; // 用户取消

      var bytes = result.files.single.bytes;
      if (bytes == null) {
        final path = result.files.single.path;
        if (path == null) {
          if (!mounted) return;
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法读取所选文件')));
          return;
        }
        bytes = await File(path).readAsBytes();
      }
      if (!mounted) return;

      final action = await _askImportMode();
      if (action == null || !mounted) return;

      if (action == 'replace') {
        await RecordSyncService.importReplace(bytes);
      } else {
        await RecordSyncService.importMerge(bytes);
      }
      try {
        await rebuildQuestionCount();
      } catch (e) {
        debugPrint('[record-sync] 重建题目统计异常: $e');
      }
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(action == 'replace' ? '已替换做题记录' : '已合并做题记录'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      debugPrint('[record-sync] 导入异常: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  Future<String?> _askImportMode() {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入方式'),
        content: const InfoHintBanner(
          message: '替换：用导入文件完全覆盖本地做题记录。\n合并：将导入的做题记录并入本地（本地已做的题优先保留）。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('merge'),
            child: const Text('合并'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('replace'),
            child: const Text('替换'),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // 清空搜索历史 / 清空全部做题记录
  // ------------------------------------------------------------------
  Future<void> _clearSearchHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空搜索历史'),
        content: const Text('确定要清空所有搜索历史记录吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await QuestionSearchRepository().clearHistory();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('搜索历史已清空')));
  }

  Future<void> _clearAllRecords() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空全部做题记录'),
        content: const Text(
          '将清空本机题目的作答、收藏、斩题、复习状态及流水，保留笔记和自制闪卡。清理会同步至医不帮已配对设备；未下载的远端记录与医考帮官方记录保留。确定继续吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await clearAllRecords();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已清空全部做题记录')));
  }

  // ------------------------------------------------------------------
  // GitHub 镜像加速选择
  // ------------------------------------------------------------------
  Future<void> _showGitHubProxyDialog() async {
    final currentPrefix = await GitHubProxyConfig.getSelectedPrefix();
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return SimpleDialog(
          title: const Text('选择 GitHub 镜像加速站'),
          children: [
            ...GitHubProxyConfig.presets.map((preset) {
              final isSelected = preset['prefix'] == currentPrefix;
              return SimpleDialogOption(
                onPressed: () async {
                  await GitHubProxyConfig.setSelectedPrefix(preset['prefix']!);
                  final name = await GitHubProxyConfig.getSelectedName();
                  if (mounted) {
                    setState(() {
                      selectedProxyName = name;
                    });
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        isSelected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: isSelected
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).hintColor,
                        size: 20,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              preset['name']!,
                              style: TextStyle(
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                              ),
                            ),
                            Text(
                              preset['description']!,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
            const Divider(),
            SimpleDialogOption(
              onPressed: () async {
                Navigator.pop(ctx);
                _showCustomProxyDialog();
              },
              child: const Row(
                children: [
                  Icon(Icons.edit_note_rounded, size: 20),
                  SizedBox(width: 12),
                  Text('自定义镜像前缀...'),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showCustomProxyDialog() async {
    final controller = TextEditingController(
      text: await GitHubProxyConfig.getSelectedPrefix(),
    );
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义 GitHub 镜像前缀'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            hintText: '如 https://my-proxy.com/',
            labelText: '镜像代理前缀 URL',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () async {
              await GitHubProxyConfig.setSelectedPrefix(controller.text.trim());
              final name = await GitHubProxyConfig.getSelectedName();
              if (mounted) {
                setState(() {
                  selectedProxyName = name;
                });
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // 手动检查更新
  // ------------------------------------------------------------------
  Future<void> _checkForUpdate() async {
    if (_updateCheckState == _UpdateCheckState.checking) return;
    if (_updateCheckState == _UpdateCheckState.hasUpdate &&
        _updateData != null) {
      await AppUpdateService().showUpdateDialog(context, _updateData!);
      return;
    }

    setState(() {
      _updateCheckState = _UpdateCheckState.checking;
    });

    try {
      final updateData = await AppUpdateService().checkUpdate();
      if (!mounted) return;
      if (updateData != null) {
        setState(() {
          _updateCheckState = _UpdateCheckState.hasUpdate;
          _updateData = updateData;
        });
        await AppUpdateService().showUpdateDialog(context, updateData);
      } else {
        setState(() {
          _updateCheckState = _UpdateCheckState.latest;
        });
      }
    } catch (e) {
      debugPrint('[check-update] 检查更新异常: $e');
      if (!mounted) return;
      setState(() {
        _updateCheckState = _UpdateCheckState.idle;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('检查更新失败：$e')));
    }
  }

  // ------------------------------------------------------------------
  // UI
  // ------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        children: [
          const _SectionTitle(title: '外观'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: _buildThemeSelector(),
          ),
          const SizedBox(height: 10),
          ListenableBuilder(
            listenable: ThemeController.instance,
            builder: (context, _) {
              final tc = ThemeController.instance;
              final colorValue = tc.themeColorMode == ThemeColorMode.system
                  ? '跟随系统'
                  : '自定义';
              final durationValue = '${tc.animationDuration.inMilliseconds} ms';
              return InfoCard(
                children: [
                  IconTile(
                    icon: Icons.palette_outlined,
                    label: '主题颜色',
                    value: colorValue,
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      pushAdaptiveModalPage(
                        context,
                        desktopConstraints: const BoxConstraints(
                          maxWidth: 580,
                          maxHeight: 680,
                        ),
                        builder: (context) => const SetThemeColorPage(),
                      );
                    },
                  ),
                  IconTile(
                    icon: Icons.speed_outlined,
                    label: '动画时长',
                    value: durationValue,
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      pushAdaptiveModalPage(
                        context,
                        desktopConstraints: const BoxConstraints(
                          maxWidth: 580,
                          maxHeight: 600,
                        ),
                        builder: (context) => const SetDurationPage(),
                      );
                    },
                  ),
                  IconTile(
                    icon: Icons.view_quilt_outlined,
                    label: '题目页板块设置',
                    value: '排序与显隐',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      pushAdaptiveModalPage(
                        context,
                        builder: (context) => const QuestionSectionsPage(),
                      );
                    },
                  ),
                  IconTile(
                    icon: Icons.navigation_outlined,
                    label: '底栏与导航设置',
                    value: '排序与显隐',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      pushAdaptiveModalPage(
                        context,
                        builder: (context) => const BottomNavSettingsPage(),
                      );
                    },
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          const _SectionTitle(title: '通用'),
          InfoCard(
            children: [
              IconTile(
                icon: Icons.system_update_alt,
                label: '接受应用更新',
                trailing: Switch(
                  value: acceptUpdate,
                  onChanged: (v) {
                    setState(() => acceptUpdate = v);
                    _setBool(keyAcceptUpdate, v);
                  },
                ),
              ),
              IconTile(
                icon: Icons.play_circle_outline,
                label: '启动自动继续上次进度',
                trailing: Switch(
                  value: autoResume,
                  onChanged: (v) {
                    setState(() => autoResume = v);
                    _setBool(keyAutoResume, v);
                  },
                ),
              ),
              IconTile(
                icon: Icons.style,
                label: '默认刷题模式',
                trailing: DropdownButton<int>(
                  value: mode,
                  underline: const SizedBox.shrink(),
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() => mode = v);
                    _prefs.setInt('mode', v);
                  },
                  items: [
                    for (var i = 0; i < AppStrings.modesList.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text(AppStrings.modesList[i]),
                      ),
                  ],
                ),
              ),
              IconTile(
                icon: Icons.format_align_left,
                label: '排版',
                value: '正文宽度与对齐',
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await pushAdaptiveModalPage(
                    context,
                    builder: (context) => const TypographySettingsPage(),
                  );
                  if (mounted) setState(() {});
                },
              ),
              IconTile(
                icon: Icons.format_size,
                label: '刷题字号',
                trailing: DropdownButton<double>(
                  value: fontScale,
                  underline: const SizedBox.shrink(),
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() => fontScale = v);
                    _prefs.setDouble('fontScale', v);
                  },
                  items: [
                    for (var i = 0; i < _fontScales.length; i++)
                      DropdownMenuItem(
                        value: _fontScales[i],
                        child: Text(_fontScaleLabels[i]),
                      ),
                  ],
                ),
              ),
              IconTile(
                icon: Icons.font_download_outlined,
                label: '字体',
                trailing: const Icon(Icons.chevron_right),
                onTap: () => pushAdaptiveModalPage(
                  context,
                  builder: (_) => const FontSettingsPage(),
                ),
              ),
              if (QuestionWheelSettings.isSupported)
                ValueListenableBuilder<QuestionWheelMode>(
                  valueListenable: QuestionWheelSettings.instance,
                  builder: (context, wheelMode, _) => IconTile(
                    icon: Icons.mouse_outlined,
                    label: '侧轮换题',
                    trailing: DropdownButton<QuestionWheelMode>(
                      value: wheelMode,
                      underline: const SizedBox.shrink(),
                      onChanged: (value) {
                        if (value != null) {
                          QuestionWheelSettings.instance.setMode(value);
                        }
                      },
                      items: const [
                        DropdownMenuItem(
                          value: QuestionWheelMode.perQuestion,
                          child: Text('一格一题'),
                        ),
                        DropdownMenuItem(
                          value: QuestionWheelMode.smooth,
                          child: Text('平滑滚动'),
                        ),
                      ],
                    ),
                  ),
                ),
              IconTile(
                icon: Icons.keyboard_outlined,
                label: '快捷键',
                value: '${ShortcutConfig.boundActionCount} 项已绑定',
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await pushAdaptiveModalPage(
                    context,
                    builder: (context) => const ShortcutSettingsPage(),
                  );
                  if (mounted) setState(() {});
                },
              ),
              IconTile(
                icon: Icons.psychology_outlined,
                label: '记忆复习调度算法',
                value: spacedAlgorithm == 'fsrs_lite'
                    ? '轻量化 FSRS (DSR)'
                    : '经典 SM-2',
                trailing: const Icon(Icons.chevron_right),
                onTap: _showSpacedAlgorithmDialog,
              ),
              IconTile(
                icon: Icons.edit_note_rounded,
                label: '复习笔记时先做一次题',
                trailing: Switch(
                  value: reviewNoteWithQuestion,
                  onChanged: (v) {
                    setState(() => reviewNoteWithQuestion = v);
                    _setBool(keyReviewNoteWithQuestion, v);
                  },
                ),
              ),
              IconTile(
                icon: Icons.flip_camera_android_rounded,
                label: '闪卡 3D 翻转动效',
                trailing: Switch(
                  value: flashcard3DFlip,
                  onChanged: (v) {
                    setState(() => flashcard3DFlip = v);
                    _setBool(keyFlashcard3DFlip, v);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const _SectionTitle(title: 'AI 搜索'),
          const AiSearchSettingsGroup(),
          const SizedBox(height: 14),
          const _SectionTitle(title: '医考帮'),
          InfoCard(
            children: [
              IconTile(
                icon: Icons.notifications_outlined,
                label: '登录失效弹窗',
                trailing: Switch(
                  value: showYkbReloginPrompt,
                  onChanged: (value) {
                    setState(() => showYkbReloginPrompt = value);
                    _setBool(AuthService.showReloginPromptKey, value);
                  },
                ),
              ),
              IconTile(
                icon: Icons.cloud_upload_outlined,
                label: '做题同步到医考帮',
                trailing: Switch(
                  value: syncAnswersToYkb,
                  onChanged: (v) {
                    setState(() => syncAnswersToYkb = v);
                    _setBool(keySyncAnswersToYkb, v);
                    _setBool('questionUpload', v);
                    if (v) {
                      YkbSyncService.instance.processQueue();
                    }
                  },
                ),
              ),
              IconTile(
                icon: Icons.content_cut,
                label: '同步斩题到医考帮',
                trailing: Switch(
                  value: syncCutToYkb,
                  onChanged: (v) {
                    setState(() => syncCutToYkb = v);
                    _setBool(keySyncCutToYkb, v);
                    if (v) {
                      YkbSyncService.instance.processQueue();
                    }
                  },
                ),
              ),
              IconTile(
                icon: Icons.fact_check_outlined,
                label: '每日复习做题同步到医考帮',
                trailing: Switch(
                  value: syncReviewAnswersToYkb,
                  onChanged: (v) {
                    setState(() => syncReviewAnswersToYkb = v);
                    _setBool(keySyncReviewAnswersToYkb, v);
                    if (v) {
                      YkbSyncService.instance.processQueue();
                    }
                  },
                ),
              ),
              IconTile(
                icon: Icons.auto_delete_outlined,
                label: '每日复习熟练斩题同步到医考帮',
                trailing: Switch(
                  value: syncReviewCutToYkb,
                  onChanged: (v) {
                    setState(() => syncReviewCutToYkb = v);
                    _setBool(keySyncReviewCutToYkb, v);
                    if (v) {
                      YkbSyncService.instance.processQueue();
                    }
                  },
                ),
              ),
              IconTile(
                icon: Icons.note_alt_outlined,
                label: '同步笔记到医考帮',
                trailing: Switch(
                  value: syncNotesToYkb,
                  onChanged: (v) {
                    setState(() => syncNotesToYkb = v);
                    _setBool(keySyncNotesToYkb, v);
                    if (v) {
                      NoteService.instance.processQueue();
                    }
                  },
                ),
              ),
              IconTile(
                icon: Icons.replay,
                label: '章节重做同步到医考帮',
                //value: '仅整章重做时同步，重做错题不同步',
                trailing: Switch(
                  value: syncRedoToYkb,
                  onChanged: (v) {
                    setState(() => syncRedoToYkb = v);
                    _setBool(keySyncRedoToYkb, v);
                    if (v) {
                      YkbSyncService.instance.processQueue();
                    }
                  },
                ),
              ),
              IconTile(
                icon: Icons.cloud_download_outlined,
                label: '拉取医考帮做题记录',
                trailing: Switch(
                  value: syncYkbProgressEnabled,
                  onChanged: (v) {
                    setState(() => syncYkbProgressEnabled = v);
                    _setBool(keySyncYkbProgressEnabled, v);
                  },
                ),
              ),
              IconTile(
                icon: Icons.visibility_off_outlined,
                label: '启动后静默同步',
                trailing: Switch(
                  value: syncYkbSilent,
                  onChanged: (v) {
                    setState(() => syncYkbSilent = v);
                    _setBool(keySyncYkbSilent, v);
                  },
                ),
              ),
              IconTile(
                icon: Icons.timer_outlined,
                label: '拉取时模拟延迟抖动',
                trailing: Switch(
                  value: syncYkbJitter,
                  onChanged: (v) {
                    setState(() => syncYkbJitter = v);
                    _setBool(keySyncYkbJitter, v);
                  },
                ),
              ),
              IconTile(
                icon: Icons.person_outline,
                label: '模拟刷题节奏',
                trailing: Switch(
                  value: syncYkbPacing,
                  onChanged: (v) {
                    setState(() => syncYkbPacing = v);
                    _setBool(keySyncYkbPacing, v);
                  },
                ),
              ),
              ...CourseSyncAction.values.map(
                (action) => ListenableBuilder(
                  listenable: CourseSyncActions.instance,
                  builder: (context, _) => IconTile(
                    icon: action.icon,
                    label: '首页显示「${action.label}」',
                    trailing: Switch(
                      value: CourseSyncActions.instance.isVisible(action),
                      onChanged: (value) =>
                          CourseSyncActions.instance.setVisible(action, value),
                    ),
                  ),
                ),
              ),
              IconTile(
                icon: Icons.sync,
                label: '启动后自动增量同步题库',
                trailing: Switch(
                  value: smartBankSyncEnabled,
                  onChanged: (v) {
                    setState(() => smartBankSyncEnabled = v);
                    _setBool(keySmartBankSync, v);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const _SectionTitle(title: '题库更新'),
          const BankSubscriptionSettings(),
          const SizedBox(height: 14),
          _SectionTitle(title: '同步调试'),
          InfoCard(
            children: [
              IconTile(
                icon: Icons.bug_report_outlined,
                label: '记录同步调试日志',
                trailing: Switch(
                  value: syncDebugLogEnabled,
                  onChanged: (value) {
                    setState(() => syncDebugLogEnabled = value);
                    _setBool(SyncDebugLog.enabledKey, value);
                  },
                ),
              ),
              if (syncDebugLogEnabled)
                IconTile(
                  icon: Icons.receipt_long_outlined,
                  label: '查看同步调试日志',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SyncDebugLogPage(preferences: _prefs),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          const _SectionTitle(title: '做题记录'),
          InfoCard(
            children: [
              IconTile(
                icon: Icons.cloud_sync,
                label: '多端做题记录同步',
                value: CloudSyncService.instance.isConfigured ? '已开启' : '未开启',
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (context) => const CloudSyncPage(),
                    ),
                  );
                  if (mounted) setState(() {});
                },
              ),
              IconTile(
                icon: Icons.build,
                label: '重新统计',
                onTap: _confirmRebuild,
              ),
              IconTile(
                icon: Icons.ios_share,
                label: '导出做题记录',
                onTap: _exportRecords,
              ),
              IconTile(
                icon: Icons.download,
                label: '导入做题记录',
                onTap: _importRecords,
              ),
              IconTile(
                icon: Icons.history,
                label: '清空搜索历史',
                onTap: _clearSearchHistory,
              ),
              IconTile(
                icon: Icons.delete_forever,
                label: '清空全部做题记录',
                iconColor: colorScheme.error,
                labelColor: colorScheme.error,
                onTap: _clearAllRecords,
              ),
            ],
          ),
          const SizedBox(height: 14),
          const _SectionTitle(title: '关于'),
          InfoCard(
            children: [
              IconTile(
                icon: Icons.info_outline,
                label: '关于医不帮',
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await pushAdaptiveModalPage(
                    context,
                    builder: (context) => const AboutPage(),
                  );
                  if (mounted) {
                    setState(() {
                      developerModeEnabled =
                          _prefs.getBool(AppStrings.keyDeveloperModeEnabled) ??
                          false;
                    });
                  }
                },
              ),
              if (developerModeEnabled)
                IconTile(
                  icon: Icons.developer_mode,
                  label: '开发者模式',
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    pushAdaptiveModalPage(
                      context,
                      desktopConstraints: const BoxConstraints(
                        maxWidth: 780,
                        maxHeight: 850,
                      ),
                      builder: (context) => const DeveloperPage(),
                    );
                  },
                ),
              IconTile(
                icon: Icons.alt_route_rounded,
                label: 'GitHub 镜像加速',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      selectedProxyName,
                      style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    const Icon(Icons.chevron_right),
                  ],
                ),
                onTap: _showGitHubProxyDialog,
              ),
              IconTile(
                icon: Icons.system_update,
                label: '检查更新',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_updateCheckState == _UpdateCheckState.checking)
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Text(
                        _updateCheckState == _UpdateCheckState.idle
                            ? '点击获取'
                            : (_updateCheckState == _UpdateCheckState.hasUpdate
                                  ? '发现新版本'
                                  : '已是最新'),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              _updateCheckState == _UpdateCheckState.hasUpdate
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color:
                              _updateCheckState == _UpdateCheckState.hasUpdate
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
                      size: 20,
                    ),
                  ],
                ),
                onTap: _checkForUpdate,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildThemeSelector() {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeController.instance,
      builder: (context, mode, _) {
        return SegmentedButton<ThemeMode>(
          segments: const [
            ButtonSegment(
              value: ThemeMode.light,
              label: Text('浅色'),
              icon: Icon(Icons.light_mode),
            ),
            ButtonSegment(
              value: ThemeMode.dark,
              label: Text('深色'),
              icon: Icon(Icons.dark_mode),
            ),
            ButtonSegment(
              value: ThemeMode.system,
              label: Text('跟随系统'),
              icon: Icon(Icons.brightness_auto),
            ),
          ],
          selected: {mode},
          onSelectionChanged: (selection) =>
              ThemeController.instance.setTheme(selection.first),
          showSelectedIcon: false,
        );
      },
    );
  }

  Future<void> _showSpacedAlgorithmDialog() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) {
        String current = spacedAlgorithm;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('记忆复习调度算法'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // ignore: deprecated_member_use
                    RadioListTile<String>(
                      title: const Text('经典 SM-2 算法'),
                      subtitle: const Text(
                        'SuperMemo 经典启发式算法，规律稳定，根据简易度因子(EF)动态调整复习间隔。',
                      ),
                      value: 'sm2',
                      // ignore: deprecated_member_use
                      groupValue: current,
                      // ignore: deprecated_member_use
                      onChanged: (val) {
                        if (val != null) setDialogState(() => current = val);
                      },
                    ),
                    const Divider(),
                    // ignore: deprecated_member_use
                    RadioListTile<String>(
                      title: const Text('轻量化 FSRS 算法 (DSR模型)'),
                      subtitle: const Text(
                        '现代科学记忆模型，基于记忆稳定性与难度双维度推演，杜绝遗忘陷阱，复习效率更优。',
                      ),
                      value: 'fsrs_lite',
                      // ignore: deprecated_member_use
                      groupValue: current,
                      // ignore: deprecated_member_use
                      onChanged: (val) {
                        if (val != null) setDialogState(() => current = val);
                      },
                    ),
                    const SizedBox(height: 12),
                    const InfoHintBanner(
                      message:
                          '轻量化 FSRS 采用成熟神经记忆参数集，无需在手机本地运行耗电拟合，切换后新复习题目即刻生效。',
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(current),
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );

    if (selected != null && selected != spacedAlgorithm) {
      setState(() => spacedAlgorithm = selected);
      await _prefs.setString(keySpacedAlgorithm, selected);
    }
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  const _SectionTitle({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 10, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
