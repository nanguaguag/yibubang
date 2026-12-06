import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yibubang/screens/question_detail/question_wheel_pager.dart';
import 'package:yibubang/screens/question_detail_page.dart';

void main() {
  final windows = TargetPlatformVariant({TargetPlatform.windows});

  Future<void> pumpPager(WidgetTester tester) async {
    final controller = PageController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        scrollBehavior: MyCustomScrollBehavior(),
        home: Scaffold(
          body: QuestionWheelPager(
            controller: controller,
            onPageChanged: (_) {},
            itemCount: 3,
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

  testWidgets('horizontal wheel pulses blend across frames and settle once', (
    tester,
  ) async {
    await pumpPager(tester);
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
