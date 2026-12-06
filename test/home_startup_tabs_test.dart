import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:yibubang/common/shortcut_config.dart';
import 'package:yibubang/models/bottom_nav_config.dart';
import 'package:yibubang/repositories/question_bank_repository.dart';
import 'package:yibubang/screens/choosed_subjects_page.dart';
import 'package:yibubang/screens/daily_plan_page.dart';
import 'package:yibubang/screens/home_page.dart';
import 'package:yibubang/screens/my_page.dart';
import 'package:yibubang/screens/question_detail_page.dart';
import 'package:yibubang/screens/statistics_page.dart';
import 'support/startup_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StartupFixture fixture;
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    PackageInfo.setMockInitialValues(
      appName: '医不帮',
      packageName: 'yibubang',
      version: '2.2.3',
      buildNumber: '213',
      buildSignature: 'test',
    );
  });
  setUp(() async {
    fixture = await StartupFixture.create();
    await ShortcutConfig.load();
    await ShortcutConfig.resetAll();
    // 仓库共享 Future 在真实时钟 Zone 初始化，避免跨部件 fake 时钟缓存。
    await QuestionBankRepository().initialize();
    BottomNavConfig.configNotifier.value = BottomNavConfig.getDefaultItems();
  });
  tearDown(() => fixture.close());
  void size(WidgetTester tester, Size value) {
    tester.view.physicalSize = value;
    tester.view.devicePixelRatio = 1;
  }

  Future<void> mount(WidgetTester tester, {double width = 1000}) async {
    size(tester, Size(width, 900));
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const MaterialApp(home: HomePage()));
    await pumpReady(tester, find.text('启动课程'));
  }

  Future<void> select(WidgetTester tester, String text) async {
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationRail),
        matching: find.text(text),
      ),
    );
    await tester.pump();
  }

  Future<void> planReady(WidgetTester tester) =>
      pumpReady(tester, find.text('默认每日刷题计划'));

  testWidgets('桌面首页只初始化选中课程，隐藏统计/计划/我的不挂载', (tester) async {
    await mount(tester);
    expect(
      find.byType(ChoosedSubjectsPage, skipOffstage: false),
      findsOneWidget,
    );
    expect(find.byType(DailyPlanPage, skipOffstage: false), findsNothing);
    expect(find.byType(StatisticsPage, skipOffstage: false), findsNothing);
    expect(find.byType(MyPage, skipOffstage: false), findsNothing);
    expect(
      await tester.runAsync(() => fixture.userDb.query('ReviewPlans')),
      isEmpty,
    );
    expect(
      tester
          .widget<NavigationRail>(find.byType(NavigationRail))
          .destinations
          .length,
      5,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('首次访问加载计划，反复切换保留已访问页面和课程展开状态', (tester) async {
    await mount(tester);
    await tester.tap(find.text('启动课程'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('启动章节'), findsOneWidget);
    final courses = tester.state(find.byType(ChoosedSubjectsPage));
    await select(tester, '每日计划');
    await planReady(tester);
    final plan = tester.state(find.byType(DailyPlanPage));
    await select(tester, '我的课程');
    expect(tester.state(find.byType(ChoosedSubjectsPage)), same(courses));
    expect(find.text('启动章节'), findsOneWidget);
    await select(tester, '每日计划');
    expect(tester.state(find.byType(DailyPlanPage)), same(plan));
    expect(
      (await tester.runAsync(
        () => fixture.userDb.query('ReviewPlans'),
      ))!.length,
      1,
    );
    expect(find.byType(StatisticsPage, skipOffstage: false), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('自定义首个Tab生效，隐藏课程不会被提前初始化', (tester) async {
    final items = BottomNavConfig.getDefaultItems();
    items.insert(0, items.removeAt(items.indexWhere((i) => i.id == 'profile')));
    await BottomNavConfig.saveConfig(items);
    size(tester, const Size(1000, 900));
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const MaterialApp(home: HomePage()));
    await pumpUntil(
      tester,
      () =>
          tester
                  .widget<NavigationRail>(find.byType(NavigationRail))
                  .destinations
                  .first
                  .label
              is Text &&
          find.byType(MyPage).evaluate().isNotEmpty,
    );
    // 先前默认首项可能在配置从磁盘读入前已挂载，读入后只显示用户的首项。
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      0,
    );
    expect(find.byType(DailyPlanPage, skipOffstage: false), findsNothing);
    expect(find.byType(StatisticsPage, skipOffstage: false), findsNothing);
    await select(tester, '我的课程');
    await pumpReady(tester, find.text('启动课程'));
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      1,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('导航重排和禁用未访问Tab保留已访问状态，不加载被禁用统计', (tester) async {
    await mount(tester);
    await select(tester, '每日计划');
    await planReady(tester);
    final plan = tester.state(find.byType(DailyPlanPage));
    await select(tester, '我的课程');
    final items = BottomNavConfig.getDefaultItems();
    items.firstWhere((i) => i.id == 'statistics').enabled = false;
    items.insert(1, items.removeAt(items.indexWhere((i) => i.id == 'profile')));
    await tester.runAsync(() => BottomNavConfig.saveConfig(items));
    await tester.pump();
    expect(find.byType(StatisticsPage, skipOffstage: false), findsNothing);
    expect(find.byType(MyPage, skipOffstage: false), findsNothing);
    await select(tester, '每日计划');
    expect(tester.state(find.byType(DailyPlanPage)), same(plan));
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      2,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('宽窄布局切换保持选择索引，窄屏滑动仍显示下一Tab', (tester) async {
    await mount(tester);
    await select(tester, '统计');
    await pumpReady(tester, find.byType(StatisticsPage));
    size(tester, const Size(600, 900));
    await tester.pump();
    await pumpReady(tester, find.byType(StatisticsPage));
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      3,
    );
    expect(
      tester.widget<PageView>(find.byType(PageView)).controller!.page!.round(),
      3,
    );
    await tester.drag(find.byType(PageView), const Offset(-350, 0));
    await tester.pump(const Duration(milliseconds: 600));
    await pumpReady(tester, find.byType(MyPage));
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      4,
    );
    size(tester, const Size(1000, 900));
    await tester.pump();
    await pumpUntil(
      tester,
      () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      4,
    );
    expect(find.byType(MyPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('鼠标和自定义快捷键都能在 Windows 聚焦 AI 搜索', (tester) async {
    await mount(tester);
    final field = find.byKey(const ValueKey('ai_input'));
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await pumpUntil(
      tester,
      () =>
          field.evaluate().isNotEmpty &&
          tester.widget<TextField>(field).focusNode!.hasFocus,
    );

    final composerFocus = tester.widget<TextField>(field).focusNode!;
    await select(tester, '我的课程');
    expect(find.byType(ChoosedSubjectsPage), findsOneWidget);
    expect(composerFocus.hasFocus, isFalse);

    await tester.tap(
      find.descendant(of: find.byType(NavigationRail), matching: find.text('AI 搜索')),
      kind: PointerDeviceKind.mouse,
    );
    await pumpUntil(tester, () => composerFocus.hasFocus);
    await select(tester, '我的课程');

    await tester.runAsync(
      () => ShortcutConfig.assignBinding(
        ShortcutAction.homeAiSearch,
        const KeyBinding(LogicalKeyboardKey.f6),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await pumpUntil(
      tester,
      () => field.evaluate().isNotEmpty &&
          tester.widget<TextField>(field).focusNode!.hasFocus,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('首页 Space 恢复保存的题目，输入时不会跳转', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('lastProgressBankId', 'fixture');
    await prefs.setString('lastSubjectId', 's');
    await prefs.setString('lastChapterId', 'c');
    await prefs.setInt('lastQIndex', 0);
    await mount(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    final field = find.byKey(const ValueKey('ai_input'));
    await pumpUntil(
      tester,
      () =>
          field.evaluate().isNotEmpty &&
          tester.widget<TextField>(field).focusNode!.hasFocus,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.byType(QuestionDetailPage), findsNothing);
    expect(field, findsOneWidget);

    await select(tester, '我的课程');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await pumpReady(tester, find.byType(QuestionDetailPage));
    expect(
      tester
          .widget<QuestionDetailPage>(find.byType(QuestionDetailPage))
          .questions
          .single
          .id,
      'q',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
