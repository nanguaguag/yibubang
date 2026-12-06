import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/common/question_wheel_settings.dart';
import 'package:yibubang/widgets/theme_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yibubang/screens/question_detail/question_wheel_pager.dart';
import 'package:yibubang/screens/question_detail_page.dart';

void main() {
  final windows = TargetPlatformVariant({TargetPlatform.windows});

  Future<void> pumpPager(
    WidgetTester tester, {
    QuestionWheelMode mode = QuestionWheelMode.perQuestion,
    Duration duration = const Duration(milliseconds: 300),
    int initialPage = 0,
    ValueChanged<int>? onPageChanged,
    bool reducedMotion = false,
    int? nativePixels,
    double devicePixelRatio = 1,
  }) async {
    tester.view.devicePixelRatio = devicePixelRatio;
    tester.view.physicalSize = Size(
      800 * devicePixelRatio,
      600 * devicePixelRatio,
    );
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    const window = MethodChannel('yibubang/window');
    messenger.setMockMethodCallHandler(window, (_) async => nativePixels);
    addTearDown(() => messenger.setMockMethodCallHandler(window, null));
    await QuestionWheelSettings.instance.load();
    await QuestionWheelSettings.instance.setMode(mode);
    await ThemeController.instance.setAnimationDuration(duration);
    addTearDown(() async {
      await ThemeController.instance.setAnimationDuration(
        const Duration(milliseconds: 300),
      );
    });
    final controller = PageController(initialPage: initialPage);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        scrollBehavior: MyCustomScrollBehavior(),
        builder: reducedMotion
            ? (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              )
            : null,
        home: Scaffold(
          body: QuestionWheelPager(
            controller: controller,
            onPageChanged: onPageChanged ?? (_) {},
            itemCount: 5,
            itemBuilder: (context, index) => ListView.builder(
              key: ValueKey(index),
              itemExtent: 50,
              itemCount: 50,
              itemBuilder: (_, i) => Text('Page ${index + 1} / Row ${i + 1}'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  PageController pageController(WidgetTester tester) =>
      tester.widget<PageView>(find.byType(PageView)).controller!;

  Future<void> wheel(WidgetTester tester, Offset delta) =>
      tester.sendEventToBinding(
        PointerScrollEvent(
          kind: PointerDeviceKind.mouse,
          position: tester.getCenter(find.byType(PageView)),
          scrollDelta: delta,
        ),
      );

  testWidgets('one detent jumps without an intermediate frame at 0 ms', (
    tester,
  ) async {
    final visited = <int>[];
    await pumpPager(
      tester,
      duration: Duration.zero,
      onPageChanged: visited.add,
    );
    final controller = pageController(tester);
    await wheel(tester, const Offset(100, 0));
    expect(controller.page, 1);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await wheel(tester, const Offset(0, 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(controller.page, 2);
    expect(visited, [1, 2]);
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester, const Offset(0, 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(controller.page, 2);
    final currentQuestion = find.descendant(
      of: find.byKey(const ValueKey(2)),
      matching: find.byType(Scrollable),
    );
    expect(tester.state<ScrollableState>(currentQuestion).position.pixels, 100);
    await tester.pumpAndSettle();
  }, variant: windows);

  testWidgets(
    'fractional and batched wheel events use the Windows step and DPI',
    (tester) async {
      // Six lines in Windows => 200 physical or 100 logical pixels per detent.
      await pumpPager(
        tester,
        duration: Duration.zero,
        nativePixels: 200,
        devicePixelRatio: 2,
      );
      final controller = pageController(tester);
      for (var i = 0; i < 3; i++) {
        await wheel(tester, const Offset(25, 0));
        expect(controller.page, 0);
      }
      await wheel(tester, const Offset(25, 0));
      expect(controller.page, 1);
      await tester.pump();
      await wheel(tester, const Offset(200, 0));
      expect(controller.page, 3);
      await tester.pump();
      await wheel(tester, const Offset(30, 0));
      await wheel(tester, const Offset(-100, 0));
      expect(controller.page, 2);
    },
    variant: windows,
  );

  testWidgets('50 ms animation and rapid detents keep both requested steps', (
    tester,
  ) async {
    await pumpPager(tester, duration: const Duration(milliseconds: 50));
    final controller = pageController(tester);
    await wheel(tester, const Offset(100, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(controller.page, inExclusiveRange(0, 1));
    await wheel(tester, const Offset(100, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 25));
    expect(controller.page, inExclusiveRange(0, 2));
    await tester.pump(const Duration(milliseconds: 25));
    expect(controller.page, 2);
  }, variant: windows);

  testWidgets('smooth mode jumps with system reduced motion', (tester) async {
    await pumpPager(
      tester,
      mode: QuestionWheelMode.smooth,
      duration: const Duration(milliseconds: 50),
      reducedMotion: true,
    );
    final controller = pageController(tester);
    await wheel(tester, const Offset(100, 0));
    expect(controller.page, 1);
    expect(tester.hasRunningAnimations, isFalse);
  }, variant: windows);

  testWidgets('smooth mode at zero ms jumps without accessibility mode', (
    tester,
  ) async {
    await pumpPager(
      tester,
      mode: QuestionWheelMode.smooth,
      duration: Duration.zero,
    );
    final controller = pageController(tester);
    await wheel(tester, const Offset(100, 0));
    expect(controller.page, 1);
    expect(tester.hasRunningAnimations, isFalse);
  }, variant: windows);

  testWidgets('wheel mode defaults to per-question and persists smooth', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    const window = MethodChannel('yibubang/window');
    messenger.setMockMethodCallHandler(window, (_) async => 100);
    addTearDown(() => messenger.setMockMethodCallHandler(window, null));
    final settings = QuestionWheelSettings.instance;
    await settings.load();
    expect(settings.value, QuestionWheelMode.perQuestion);
    await settings.setMode(QuestionWheelMode.smooth);
    settings.value = QuestionWheelMode.perQuestion;
    await settings.load();
    expect(settings.value, QuestionWheelMode.smooth);
  }, variant: windows);

  testWidgets('horizontal wheel pulses blend across frames and settle once', (
    tester,
  ) async {
    await pumpPager(tester, mode: QuestionWheelMode.smooth);
    final controller = pageController(tester);
    await wheel(tester, const Offset(140, 0));
    expect(controller.position.pixels, 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(controller.position.pixels, inExclusiveRange(0, 140));

    for (var i = 0; i < 3; i++) {
      await wheel(tester, const Offset(140, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 92));
    expect(controller.position.pixels, closeTo(560, 8));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(controller.page, closeTo(1, 0.001));
  }, variant: windows);

  testWidgets('vertical wheel and precision trackpad keep the direct paths', (
    tester,
  ) async {
    await pumpPager(tester);
    final controller = pageController(tester);
    await wheel(tester, const Offset(-220, 0));
    expect(controller.position.pixels, 0); // Don't arm an edge overscroll.
    await wheel(tester, const Offset(0, 150));
    await tester.pumpAndSettle();
    final list = find.descendant(
      of: find.byKey(const ValueKey(0)),
      matching: find.byType(Scrollable),
    );
    expect(tester.state<ScrollableState>(list).position.pixels, 150);
    expect(controller.page, 0);

    final cursor = tester.getCenter(find.byType(PageView));
    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await trackpad.panZoomStart(cursor);
    await trackpad.panZoomUpdate(
      cursor,
      pan: const Offset(-70, 0),
      timeStamp: const Duration(milliseconds: 16),
    );
    final before = controller.position.pixels;
    await trackpad.panZoomUpdate(
      cursor,
      pan: const Offset(-150, 0),
      timeStamp: const Duration(milliseconds: 32),
    );
    expect(controller.position.pixels - before, closeTo(80, 1));
    await trackpad.panZoomEnd(timeStamp: const Duration(milliseconds: 48));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: windows);
}
